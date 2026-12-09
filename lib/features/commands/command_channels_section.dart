import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/tool_call_record.dart';
import 'command_channel_card.dart';
import 'command_channel_driver.dart';
import 'command_channels_controller.dart';
import 'root_command_dialog.dart';

/// Android 命令通道分区（巧月分组卡片外观）。
class CommandChannelsSection extends ConsumerStatefulWidget {
  const CommandChannelsSection({super.key});

  @override
  ConsumerState<CommandChannelsSection> createState() =>
      _CommandChannelsSectionState();
}

class _CommandChannelsSectionState
    extends ConsumerState<CommandChannelsSection> {
  bool _busy = false;

  Future<void> _operate(Future<void> Function() action) async {
    if (_busy ||
        ref.read(commandChannelsControllerProvider).value?.busy == true) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _perform(CommandChannelAction action) async {
    final status = ref
        .read(commandChannelsControllerProvider)
        .value
        ?.statuses
        .where((status) => status.channel == 'shizuku')
        .firstOrNull;
    if (!commandChannelActions(status?.state).contains(action)) return;
    final controller = ref.read(commandChannelsControllerProvider.notifier);
    await _operate(() async {
      switch (action) {
        case CommandChannelAction.open:
          await controller.open('shizuku');
        case CommandChannelAction.authorize:
          await controller.authorize('shizuku');
        case CommandChannelAction.initialize:
          await controller.initialize('shizuku');
        case CommandChannelAction.retry:
          await controller.refresh();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(commandChannelsControllerProvider);
    final shizuku = value.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (error, _) => QiaoyueStatusBanner(
        icon: LucideIcons.circleAlert,
        title: error is Failure ? error.userMessage : '系统能力状态读取失败',
        tone: QiaoyuePillTone.warning,
        action: TextButton(
          onPressed: () => ref.invalidate(commandChannelsControllerProvider),
          child: const Text('重试'),
        ),
      ),
      data: (state) {
        final controller = ref.read(commandChannelsControllerProvider.notifier);
        final locked = state.busy || _busy;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s,
          children: [
            CommandChannelCard(
              enabled: state.settings.enabled(ExecutionChannel.shizuku),
              locked: locked || state.settings.root,
              loading: _busy || state.busy,
              status: state.statuses
                  .where((status) => status.channel == 'shizuku')
                  .firstOrNull,
              onEnabled: (value) =>
                  _operate(() => controller.setShizukuEnabled(value)),
              onAction: _perform,
            ),
            if (state.error != null)
              Semantics(
                liveRegion: true,
                child: QiaoyueFieldError(state.error!),
              ),
          ],
        );
      },
    );
    final state = value.value;
    final activeChannel = state?.activeShellChannel ?? ExecutionChannel.app;
    final activeChannelLabel = switch (activeChannel) {
      ExecutionChannel.root => 'Root · UID 0',
      ExecutionChannel.shizuku =>
        state?.shizukuUid == null
            ? 'Shizuku'
            : 'Shizuku · UID ${state!.shizukuUid}',
      _ => '应用权限',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: 'Android 执行方式'),
        const SizedBox(height: 8),
        shizuku,
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
          const SizedBox(height: 10),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.terminal,
                title: 'Root 模式',
                subtitle: 'Android 命令与虚拟屏',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: state?.settings.root ?? false,
                  onChanged: state == null || state.busy || _busy
                      ? null
                      : (enabled) => _operate(
                          () => ref
                              .read(commandChannelsControllerProvider.notifier)
                              .setRootEnabled(enabled),
                        ),
                ),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.squareTerminal,
                title: '手动命令',
                subtitle: '当前通道：$activeChannelLabel',
                onTap: _busy || state?.busy == true
                    ? null
                    : () => showAppDialog<void>(
                        context: context,
                        barrierDismissible: false,
                        builder: (context) => RootCommandDialog(
                          driver: ref.read(commandChannelDriverProvider),
                          channel: activeChannel,
                          uid: state?.shizukuUid,
                        ),
                      ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
