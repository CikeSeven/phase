import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/media_generation.dart';
import '../../data/models/permission_mode.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/mcp_server_repository.dart';
import '../../data/repositories/media_generation_repository.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/skill_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../chat/chat_providers.dart';
import '../commands/command_channels_controller.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_setup_controller.dart';
import '../media_generation/media_generation_settings_dialog.dart';
import '../tools/tool_permission_rules_controller.dart';
import '../tools/tool_presentation.dart';
import '../web_search/web_search_controller.dart';
import '../workspace/workspace_controller.dart';
import 'default_permission_mode_controller.dart';
import 'default_permission_mode_sheet.dart';
import 'theme_mode_controller.dart';
import 'theme_mode_dialog.dart';

/// 巧月设置首页：衬线大标题、搜索条、丝线就绪情况总览卡、六组实值分组卡片。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(executionSetupControllerProvider.notifier).load());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(executionSetupControllerProvider.notifier).load());
    }
  }

  Future<void> _openMediaSheet() async {
    final imageRepo = ref.read(imageGenerationRepositoryProvider);
    final videoRepo = ref.read(videoGenerationRepositoryProvider);
    final selected = await showAppOptionSheet<MediaGenerationRepository>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final imageModel = imageRepo.read()?.target.modelId;
        final videoModel = videoRepo.read()?.target.modelId;
        return AppSheet(
          title: '图像与视频',
          scrollableChild: false,
          fitContent: true,
          child: QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.image,
                title: MediaGenerationKind.image.label,
                subtitle: imageModel == null ? '未设置' : '当前：$imageModel',
                onTap: () => Navigator.of(sheetContext).pop(imageRepo),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.video,
                title: MediaGenerationKind.video.label,
                subtitle: videoModel == null ? '未设置' : '当前：$videoModel',
                onTap: () => Navigator.of(sheetContext).pop(videoRepo),
              ),
            ],
          ),
        );
      },
    );
    if (selected == null || !mounted) return;
    await showAppDialog<void>(
      context: context,
      builder: (_) => MediaGenerationSettingsDialog(repository: selected),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final themeMode = ref.watch(themeModeControllerProvider);
    final defaultPermissionMode = ref.watch(
      defaultPermissionModeControllerProvider,
    );
    final providers = ref.watch(providerProfilesProvider).value ?? const [];
    final modelCount = providers.fold<int>(
      0,
      (sum, item) => sum + item.models.length,
    );
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final imageModel = ref
        .watch(imageGenerationRepositoryProvider)
        .read()
        ?.target
        .modelId;
    final videoModel = ref
        .watch(videoGenerationRepositoryProvider)
        .read()
        ?.target
        .modelId;

    final execState = ref.watch(executionSetupControllerProvider).value;
    final capabilities = execState?.capabilities.value;
    final accessibilityOk = capabilities?.accessibilityConnected ?? false;
    final notificationsOk = capabilities?.notificationsAllowed ?? false;
    final cmdState = ref.watch(commandChannelsControllerProvider).value;
    final shizukuStatus = cmdState?.statuses
        .where((s) => s.channel == 'shizuku')
        .firstOrNull;
    final shizukuReady =
        (cmdState?.settings.shizuku ?? false) &&
        shizukuStatus?.state == 'ready';
    final rootEnabled = cmdState?.settings.root ?? false;

    final pendingPermCount =
        (!accessibilityOk ? 1 : 0) + (!shizukuReady && !rootEnabled ? 1 : 0);

    final rules =
        ref.watch(toolPermissionRulesControllerProvider).value ?? const [];
    final env = ref.watch(runtimeEnvironmentProvider).value;
    final envOp = ref.watch(environmentControllerProvider);
    final envReady = env?.ready == true;
    final envInstalled = env?.rootPath != null;

    final mcpEntries = ref.watch(mcpServersProvider).value ?? const [];
    final mcpEnabled = mcpEntries.where((e) => e.profile.enabled).length;
    final mcpTools = mcpEntries.fold<int>(
      0,
      (sum, e) => sum + (e.profile.enabled ? e.tools.length : 0),
    );
    final skills = ref.watch(skillInstallationsProvider).value ?? const [];
    final skillsEnabled = skills.where((s) => s.enabled).length;
    final webSearch = ref.watch(webSearchControllerProvider).value?.settings;
    final memories = ref.watch(memoriesProvider).value ?? const [];
    final globalMemories = memories.where((m) => m.assistantId == null).length;

    // 实时摘要文案
    final modelsReady = providers.isNotEmpty && modelCount > 0;
    final modelsReadinessDesc = modelsReady
        ? '${providers.length} 个服务商 · $modelCount 个模型可用'
        : '尚未配置可用模型';

    final execParts = <String>[
      if (rootEnabled)
        'Root 已开启'
      else if (shizukuReady)
        'Shizuku 已连接'
      else
        'Shizuku 未连接',
      accessibilityOk ? '无障碍服务已授权' : '无障碍服务未授权',
    ];
    final execReady = accessibilityOk && (shizukuReady || rootEnabled);
    final execReadinessDesc = execParts.join(' · ');

    final workspaceReadinessDesc = envOp.busy
        ? (envOp.uninstalling ? 'Ubuntu 24.04 · 卸载中' : 'Ubuntu 24.04 · 安装中')
        : envReady
        ? 'Ubuntu 24.04 · 已就绪'
        : envInstalled
        ? 'Ubuntu 24.04 · 未就绪'
        : 'Ubuntu 24.04 · 未安装';

    final providerSubtitle = providers.isEmpty
        ? '尚未添加服务商'
        : '${providers.length} 个服务商 · $modelCount 个模型';

    final assistantSubtitle = assistants.isEmpty
        ? '管理助手提示词与默认模型'
        : '${assistants.length} 个 · 当前：${assistants.first.name}';

    final mediaSubtitle =
        '图像：${imageModel ?? '未设置'} · 视频：${videoModel ?? '未设置'}';

    final rulesSubtitle = rules.isEmpty ? '使用默认执行规则' : '${rules.length} 条自定义规则';

    final mcpSubtitle = mcpEntries.isEmpty
        ? '未配置远程或本地服务'
        : '$mcpEnabled 个已启用 · $mcpTools 个工具';

    final skillsSubtitle = skills.isEmpty
        ? '尚未导入技能'
        : '${skills.length} 个，$skillsEnabled 个已启用';

    final searchSubtitle = webSearch == null
        ? '联网检索与搜索引擎'
        : '默认：${webSearch.selected?.name ?? '未选择'} · 每次 ${webSearch.maxResults} 条来源';

    final memorySubtitle = memories.isEmpty
        ? '暂无长期记忆'
        : '${memories.length} 条 · 全局 $globalMemories 条';

    return AppScaffold(
      title: '设置',
      hideAppBarTitle: true,
      showAppBarDivider: false,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text(
              '设置',
              style: QiaoyueTypography.serif(
                fontSize: 30,
                height: 40,
                fontWeight: FontWeight.w700,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(height: 16),
          QiaoyueSearchBar(
            hintText: '搜索设置',
            onTap: () => context.push('/settings/search'),
          ),
          const SizedBox(height: 16),
          _ReadinessCard(
            items: [
              _ReadinessNode(
                title: '模型',
                subtitle: modelsReadinessDesc,
                ready: modelsReady,
                actionLabel: modelsReady ? null : '去配置',
                onTap: () => context.push('/settings/providers'),
              ),
              _ReadinessNode(
                title: '执行通道',
                subtitle: execReadinessDesc,
                ready: execReady,
                actionLabel: execReady ? null : '去授权',
                onTap: () => context.push('/settings/execution'),
              ),
              _ReadinessNode(
                title: '工作区',
                subtitle: workspaceReadinessDesc,
                ready: envReady,
                actionLabel: envReady ? null : (envInstalled ? '去检查' : '去安装'),
                onTap: () => context.push('/settings/workspaces'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '模型与助手'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.cloud,
                title: '服务商与模型',
                subtitle: providerSubtitle,
                onTap: () => context.push('/settings/providers'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.bot,
                title: '助手',
                subtitle: assistantSubtitle,
                onTap: () => context.push('/assistants'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.image,
                title: '图像与视频',
                subtitle: mediaSubtitle,
                onTap: _openMediaSheet,
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '执行与设备'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.hand,
                title: '执行与权限',
                subtitle: 'Shizuku · 无障碍服务 · Root',
                trailing: pendingPermCount > 0
                    ? QiaoyueStatusPill(
                        label: '$pendingPermCount 项待授权',
                        tone: QiaoyuePillTone.warning,
                      )
                    : null,
                onTap: () => context.push('/settings/execution'),
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('settings-default-permission-mode'),
                icon: permissionModeIcon(defaultPermissionMode),
                title: '默认权限',
                subtitle: defaultPermissionMode.description,
                trailingText: defaultPermissionMode.label,
                onTap: () =>
                    unawaited(showDefaultPermissionModeSheet(context, ref)),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.shield,
                title: '工具规则',
                subtitle: rulesSubtitle,
                onTap: () => context.push('/settings/execution/tool-rules'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.bell,
                title: '任务通知',
                subtitle: '后台任务完成或需要确认时提醒',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: notificationsOk,
                  onChanged: (_) => unawaited(
                    ref
                        .read(executionSetupControllerProvider.notifier)
                        .openPermission(PermissionScreen.notifications),
                  ),
                ),
                onTap: () => unawaited(
                  ref
                      .read(executionSetupControllerProvider.notifier)
                      .openPermission(PermissionScreen.notifications),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '工作区'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.terminal,
                title: '环境设置',
                subtitle: 'Ubuntu 24.04 ARM64',
                trailing: QiaoyueStatusPill(
                  label: envOp.busy
                      ? (envOp.uninstalling ? '卸载中' : '安装中')
                      : envReady
                      ? '已就绪'
                      : envInstalled
                      ? '未就绪'
                      : '未安装',
                  tone: envOp.busy
                      ? QiaoyuePillTone.progress
                      : envReady
                      ? QiaoyuePillTone.ready
                      : envInstalled
                      ? QiaoyuePillTone.warning
                      : QiaoyuePillTone.neutral,
                ),
                onTap: () => context.push('/settings/workspaces'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '扩展'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.plug,
                title: 'MCP 服务',
                subtitle: mcpSubtitle,
                onTap: () => context.push('/settings/extensions/mcp'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.bookOpen,
                title: 'Skills',
                subtitle: skillsSubtitle,
                onTap: () => context.push('/settings/extensions/skills'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.globe,
                title: '网页搜索',
                subtitle: searchSubtitle,
                onTap: () => context.push('/settings/web-search'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '记忆'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.bookmark,
                title: '长期记忆',
                subtitle: memorySubtitle,
                onTap: () => context.push('/settings/memories'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '通用'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.palette,
                title: '外观',
                trailingText: themeModeLabel(themeMode),
                onTap: () => context.push('/settings/appearance'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.info,
                title: '关于相月',
                trailingText: '1.0.0 预览版',
                onTap: () => context.push('/settings/appearance'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReadinessNode {
  const _ReadinessNode({
    required this.title,
    required this.subtitle,
    required this.ready,
    required this.onTap,
    this.actionLabel,
  });

  final String title;
  final String subtitle;
  final bool ready;
  final String? actionLabel;
  final VoidCallback onTap;
}

class _ReadinessCard extends StatelessWidget {
  const _ReadinessCard({required this.items});

  final List<_ReadinessNode> items;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '就绪情况',
              style: QiaoyueTypography.serif(
                fontSize: 16,
                height: 24,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          for (var i = 0; i < items.length; i++)
            _ReadinessThreadRow(
              node: items[i],
              isFirst: i == 0,
              isLast: i == items.length - 1,
            ),
          const SizedBox(height: 6),
          Text(
            '缺少的那一项会让相关工具停用，其余照常可用。',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ],
      ),
    );
  }
}

class _ReadinessThreadRow extends StatelessWidget {
  const _ReadinessThreadRow({
    required this.node,
    required this.isFirst,
    required this.isLast,
  });

  final _ReadinessNode node;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return InkWell(
      onTap: node.onTap,
      borderRadius: AppRadius.innerAll,
      child: CustomPaint(
        painter: _ReadinessThreadPainter(
          threadColor: qy.thread,
          dotColor: node.ready ? qy.ready : qy.err,
          surfaceColor: qy.surface,
          ready: node.ready,
          connectTop: !isFirst,
          connectBottom: !isLast,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 8, 0, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      node.title,
                      style: TextStyle(
                        fontSize: 14,
                        height: 22 / 14,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                    Text(
                      node.subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              if (node.actionLabel != null) ...[
                const SizedBox(width: 10),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    node.actionLabel!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: qy.accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadinessThreadPainter extends CustomPainter {
  const _ReadinessThreadPainter({
    required this.threadColor,
    required this.dotColor,
    required this.surfaceColor,
    required this.ready,
    required this.connectTop,
    required this.connectBottom,
  });

  final Color threadColor;
  final Color dotColor;
  final Color surfaceColor;
  final bool ready;
  final bool connectTop;
  final bool connectBottom;

  @override
  void paint(Canvas canvas, Size size) {
    const cx = 10.0;
    const cy = 20.0;
    final r = ready ? 5.0 : 6.0;
    final linePaint = Paint()
      ..color = threadColor
      ..strokeWidth = 2;

    if (connectTop) {
      canvas.drawLine(Offset(cx, 0), Offset(cx, cy - r), linePaint);
    }
    if (connectBottom) {
      canvas.drawLine(Offset(cx, cy + r), Offset(cx, size.height), linePaint);
    }
    if (ready) {
      canvas.drawCircle(Offset(cx, cy), 5, Paint()..color = dotColor);
    } else {
      canvas.drawCircle(Offset(cx, cy), 6, Paint()..color = surfaceColor);
      canvas.drawCircle(
        Offset(cx, cy),
        6,
        Paint()
          ..color = dotColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_ReadinessThreadPainter oldDelegate) =>
      threadColor != oldDelegate.threadColor ||
      dotColor != oldDelegate.dotColor ||
      surfaceColor != oldDelegate.surfaceColor ||
      ready != oldDelegate.ready ||
      connectTop != oldDelegate.connectTop ||
      connectBottom != oldDelegate.connectBottom;
}
