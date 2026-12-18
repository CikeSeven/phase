import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/conversation_mode.dart';
import '../../data/models/generating_send_mode.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/permission_mode.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/mcp_server_repository.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/skill_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../browser/browser_clear_data_sheet.dart';
import '../chat/active_conversation.dart';
import '../chat/chat_providers.dart';
import '../commands/command_channels_controller.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_setup_controller.dart';
import '../media_generation/media_settings_card.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../tools/tool_permission_rules_controller.dart';
import '../tools/tool_presentation.dart';
import '../web_search/web_search_controller.dart';
import '../workspace/workspace_controller.dart';
import 'default_conversation_mode_controller.dart';
import 'default_conversation_mode_sheet.dart';
import 'default_permission_mode_controller.dart';
import 'default_permission_mode_sheet.dart';
import 'generating_send_mode_controller.dart';
import 'generating_send_mode_sheet.dart';
import 'generation_speed_display_controller.dart';
import 'input_text_animation_controller.dart';
import 'live_island_controller.dart';
import 'model_routing_controller.dart';
import 'predictive_back_controller.dart';
import 'theme_mode_controller.dart';
import 'theme_mode_dialog.dart';
import '../../core/widgets/icons/icons.dart';

/// 设置首页的六组实值分组卡片。
///
/// 副标题与状态徽章都取自各业务状态的实时值；执行通道状态在首次进入与
/// 应用回到前台时重新检测，用户去系统设置授权后返回即可就地刷新。
class SettingsHomeList extends ConsumerStatefulWidget {
  const SettingsHomeList({super.key});

  @override
  ConsumerState<SettingsHomeList> createState() => _SettingsHomeListState();
}

class _SettingsHomeListState extends ConsumerState<SettingsHomeList>
    with WidgetsBindingObserver {
  bool _savingInputTextAnimation = false;
  bool _savingGenerationSpeedDisplay = false;
  bool _savingPredictiveBack = false;
  bool _savingLiveIsland = false;
  bool _savingUiPerception = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(executionSetupControllerProvider.notifier).load());
      unawaited(ref.read(commandChannelsControllerProvider.notifier).refresh());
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
      unawaited(ref.read(commandChannelsControllerProvider.notifier).refresh());
    }
  }

  Future<void> _openMediaSheet() async {
    final repositories = [
      ref.read(imageGenerationRepositoryProvider),
      ref.read(videoGenerationRepositoryProvider),
    ];
    await showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => AppSheet(
        title: '图像与视频',
        scrollableChild: false,
        fitContent: true,
        child: MediaSettingsCard(repositories: repositories),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _toggleInputTextAnimation(bool next) async {
    if (_savingInputTextAnimation) return;
    setState(() => _savingInputTextAnimation = true);
    try {
      await ref
          .read(inputTextAnimationControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '输入框文字动画设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _savingInputTextAnimation = false);
    }
  }

  Future<void> _toggleGenerationSpeedDisplay(bool next) async {
    if (_savingGenerationSpeedDisplay) return;
    setState(() => _savingGenerationSpeedDisplay = true);
    try {
      await ref
          .read(generationSpeedDisplayControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '生成速度显示设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _savingGenerationSpeedDisplay = false);
    }
  }

  Future<void> _togglePredictiveBack(bool next) async {
    if (_savingPredictiveBack) return;
    setState(() => _savingPredictiveBack = true);
    try {
      await ref
          .read(settingsPredictiveBackControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '返回手势预测设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _savingPredictiveBack = false);
    }
  }

  Future<void> _toggleLiveIsland(
    bool next, {
    required bool notificationsOk,
    required bool liveUpdatesAllowed,
  }) async {
    if (_savingLiveIsland) return;
    setState(() => _savingLiveIsland = true);
    try {
      await ref.read(liveIslandControllerProvider.notifier).setEnabled(next);
      if (next && mounted) {
        if (!notificationsOk) {
          unawaited(
            ref
                .read(executionSetupControllerProvider.notifier)
                .openPermission(PermissionScreen.notifications),
          );
        } else if (!liveUpdatesAllowed) {
          unawaited(
            ref
                .read(executionSetupControllerProvider.notifier)
                .openPermission(PermissionScreen.liveUpdates),
          );
        }
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '灵动岛设置保存失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _savingLiveIsland = false);
    }
  }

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
    final themeMode = ref.watch(themeModeControllerProvider);
    final inputTextAnimationEnabled = ref.watch(
      inputTextAnimationControllerProvider,
    );
    final generationSpeedDisplayEnabled = ref.watch(
      generationSpeedDisplayControllerProvider,
    );
    final settingsPredictiveBackEnabled = ref.watch(
      settingsPredictiveBackControllerProvider,
    );
    final liveIslandEnabled = ref.watch(liveIslandControllerProvider);
    final generatingSendMode = ref.watch(generatingSendModeControllerProvider);
    final systemReducedMotion = AppMotion.reduce(context);
    final defaultPermissionMode = ref.watch(
      defaultPermissionModeControllerProvider,
    );
    final defaultConversationMode = ref.watch(
      defaultConversationModeControllerProvider,
    );
    final providers = ref.watch(providerProfilesProvider).value ?? const [];
    final modelRouting = ref.watch(modelRoutingControllerProvider);
    final summaryRoute = resolveModelRole(
      role: ModelRoutingRole.summaryAndTitle,
      routing: modelRouting,
      profiles: providers,
    );
    final subagentRoute = resolveModelRole(
      role: ModelRoutingRole.subagent,
      routing: modelRouting,
      profiles: providers,
    );
    final consolidationRoute = resolveModelRole(
      role: ModelRoutingRole.memoryConsolidation,
      routing: modelRouting,
      profiles: providers,
    );
    final embeddingRoute = resolveModelRole(
      role: ModelRoutingRole.memoryEmbedding,
      routing: modelRouting,
      profiles: providers,
    );
    final embeddingUnsupported =
        embeddingRoute.isResolved &&
        embeddingRoute.selection?.profile.protocol ==
            ApiProtocol.anthropicMessages;
    final hasUnavailableRoute =
        summaryRoute.isUnavailable ||
        subagentRoute.isUnavailable ||
        consolidationRoute.isUnavailable ||
        embeddingRoute.isUnavailable ||
        embeddingUnsupported;
    final modelCount = providers.fold<int>(
      0,
      (sum, item) => sum + item.models.length,
    );
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final currentAssistant = ref.watch(
      currentAssistantProvider(ref.watch(activeConversationProvider)),
    );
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

    final hasRoot = rootEnabled || (capabilities?.rootAvailable ?? false);
    final hasShizuku =
        shizukuReady || (capabilities?.shizukuAvailable ?? false);
    final activeChannelBadge = hasRoot
        ? 'Root'
        : hasShizuku
        ? 'Shizuku'
        : accessibilityOk
        ? '无障碍'
        : null;
    final permissionStatusReady = capabilities != null && cmdState != null;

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
    final personalization = ref.watch(personalizationSettingsProvider).value;
    final uiPerceptionEnabled = personalization?.uiPerceptionEnabled ?? true;

    final providerSubtitle = providers.isEmpty
        ? '尚未添加服务商'
        : '${providers.length} 个服务商 · $modelCount 个模型';

    String roleLabel(ResolvedModelRole resolved) {
      if (resolved.isUnavailable) return '已失效';
      if (resolved.isFollowingMain || resolved.selection == null) {
        return '跟随主模型';
      }
      final sel = resolved.selection!;
      final matched = sel.profile.models
          .where((m) => m.id == sel.model)
          .firstOrNull;
      return matched?.label ?? sel.model;
    }

    String embeddingRoleLabel(ResolvedModelRole resolved) {
      if (resolved.isUnavailable) return '已失效';
      final sel = resolved.selection;
      if (sel == null) return '未绑定';
      if (sel.profile.protocol == ApiProtocol.anthropicMessages) {
        return '协议不支持';
      }
      return sel.model;
    }

    final boundRoutingParts = <String>[
      if (modelRouting.summaryAndTitle != null) '摘要：${roleLabel(summaryRoute)}',
      if (modelRouting.subagent != null) '子代理：${roleLabel(subagentRoute)}',
      if (modelRouting.memoryConsolidation != null)
        '整理：${roleLabel(consolidationRoute)}',
      if (modelRouting.memoryEmbedding != null)
        '向量：${embeddingRoleLabel(embeddingRoute)}',
    ];
    final routingSubtitle = boundRoutingParts.isEmpty
        ? '跟随主对话模型'
        : boundRoutingParts.join(' · ');

    final assistantSubtitle = assistants.isEmpty
        ? '尚未创建'
        : '${assistants.length} 个 · 当前：${(currentAssistant ?? assistants.first).name}';

    final mediaSubtitle =
        '图像：${imageModel ?? '未设置'} · 视频：${videoModel ?? '未设置'}';

    final rulesSubtitle = rules.isEmpty ? '默认' : '${rules.length} 条自定义规则';

    final mcpSubtitle = mcpEntries.isEmpty
        ? '未配置'
        : '$mcpEnabled 个已启用 · $mcpTools 个工具';

    final skillsSubtitle = skills.isEmpty
        ? '尚未导入技能'
        : '${skills.length} 个，$skillsEnabled 个已启用';

    final searchSubtitle = webSearch == null
        ? '联网检索与搜索引擎'
        : '默认：${webSearch.selected?.name ?? '未选择'} · 每次 ${webSearch.maxResults} 条来源';

    final activeMemoryCount = memories
        .where((m) => m.enabled && !m.isExpired)
        .length;
    final dreamingStats = ref.watch(memoryConsolidationStatsProvider).value;
    final dreamingRunning = ref.watch(isDreamingRunningProvider);
    final isConsolidationActive =
        dreamingRunning || (dreamingStats?.activeJobs ?? 0) > 0;
    final pendingSuggestions = dreamingStats?.pendingCandidateOps ?? 0;
    final failedJobs = dreamingStats?.failedJobs ?? 0;

    final String personalizationSubtitle;
    if (personalization == null) {
      personalizationSubtitle = activeMemoryCount == 0
          ? '暂无记忆'
          : '$activeMemoryCount 条记忆';
    } else if (!personalization.personalizationEnabled) {
      personalizationSubtitle = activeMemoryCount > 0
          ? '已暂停 · $activeMemoryCount 条记忆'
          : '已暂停';
    } else if (!personalization.memoryEnabled) {
      personalizationSubtitle =
          personalization.preferences.customInstructions.trim().isNotEmpty
          ? '已设指令 · 长期记忆已关闭'
          : '长期记忆已关闭';
    } else {
      final countLabel = activeMemoryCount == 0
          ? '暂无记忆'
          : '$activeMemoryCount 条记忆';
      final modeLabel = personalization.memoryWriteDisabled
          ? '仅读取'
          : personalization.dreaming.updateMode.label;
      personalizationSubtitle = '$countLabel · $modeLabel';
    }

    final Widget? personalizationTrailing;
    if (personalization != null && !personalization.personalizationEnabled) {
      personalizationTrailing = pendingSuggestions > 0
          ? QiaoyueStatusPill(
              label: '待确认 $pendingSuggestions',
              tone: QiaoyuePillTone.neutral,
            )
          : null;
    } else if (isConsolidationActive) {
      personalizationTrailing = const QiaoyueStatusPill(
        label: '整理中',
        tone: QiaoyuePillTone.progress,
      );
    } else if (pendingSuggestions > 0) {
      personalizationTrailing = QiaoyueStatusPill(
        label: '待确认 $pendingSuggestions',
        tone: QiaoyuePillTone.progress,
      );
    } else if (failedJobs > 0) {
      personalizationTrailing = QiaoyueStatusPill(
        label: '失败 $failedJobs',
        tone: QiaoyuePillTone.warning,
      );
    } else {
      personalizationTrailing = null;
    }

    return settingsListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const QiaoyueSectionHeader(title: '模型与助手'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.cloud,
              title: '服务商与模型',
              subtitle: providerSubtitle,
              onTap: () => context.push('/settings/providers'),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-model-routing'),
              icon: QiaoyueIcons.route,
              title: '模型路由',
              subtitle: routingSubtitle,
              trailing: hasUnavailableRoute
                  ? const QiaoyueStatusPill(
                      label: '已失效',
                      tone: QiaoyuePillTone.warning,
                    )
                  : null,
              onTap: () => context.push('/settings/model-routing'),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.assistant,
              title: '助手',
              subtitle: assistantSubtitle,
              onTap: () => context.push('/assistants'),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.image,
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
              icon: QiaoyueIcons.execution,
              title: '执行与权限',
              subtitle: 'Root · Shizuku · 无障碍服务',
              trailing: activeChannelBadge != null
                  ? QiaoyueStatusPill(
                      label: activeChannelBadge,
                      tone: QiaoyuePillTone.ready,
                    )
                  : permissionStatusReady
                  ? const QiaoyueStatusPill(
                      label: '未授权',
                      tone: QiaoyuePillTone.warning,
                    )
                  : null,
              onTap: () => context.push('/settings/execution'),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-default-conversation-mode'),
              icon: conversationModeIcon(defaultConversationMode),
              title: '默认对话模式',
              subtitle: defaultConversationMode.description,
              trailingText: defaultConversationMode.label,
              onTap: () =>
                  unawaited(showDefaultConversationModeSheet(context, ref)),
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
              icon: QiaoyueIcons.toolRules,
              title: '工具规则',
              subtitle: rulesSubtitle,
              onTap: () => context.push('/settings/execution/tool-rules'),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.bell,
              iconMotion: QiaoyueMotions.bell,
              iconTrigger: notificationsOk ? true : null,
              title: '任务通知',
              subtitle: '后台回复完成或失败时提醒',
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
            if (capabilities?.liveUpdatesSupported == true) ...[
              Builder(
                builder: (context) {
                  final liveAllowed = capabilities?.liveUpdatesAllowed == true;
                  final ready = notificationsOk && liveAllowed;
                  final subtitle = !liveIslandEnabled
                      ? null
                      : ready
                      ? '实时动态 · 已允许'
                      : '系统未允许实时动态';
                  return QiaoyueSettingsRow(
                    key: const ValueKey('settings-live-island'),
                    icon: QiaoyueIcons.island,
                    title: '灵动岛',
                    subtitle: subtitle,
                    subtitleColor: liveIslandEnabled && !ready
                        ? context.qy.err
                        : null,
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: liveIslandEnabled,
                      onChanged: _savingLiveIsland
                          ? null
                          : (next) => unawaited(
                              _toggleLiveIsland(
                                next,
                                notificationsOk: notificationsOk,
                                liveUpdatesAllowed: liveAllowed,
                              ),
                            ),
                    ),
                    onTap: _savingLiveIsland
                        ? null
                        : () {
                            if (liveIslandEnabled && !ready) {
                              unawaited(
                                ref
                                    .read(
                                      executionSetupControllerProvider.notifier,
                                    )
                                    .openPermission(
                                      notificationsOk
                                          ? PermissionScreen.liveUpdates
                                          : PermissionScreen.notifications,
                                    ),
                              );
                            } else {
                              unawaited(
                                _toggleLiveIsland(
                                  !liveIslandEnabled,
                                  notificationsOk: notificationsOk,
                                  liveUpdatesAllowed: liveAllowed,
                                ),
                              );
                            }
                          },
                  );
                },
              ),
            ],
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '工作区'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.terminal,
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
              icon: QiaoyueIcons.mcp,
              title: 'MCP 服务',
              subtitle: mcpSubtitle,
              onTap: () => context.push('/settings/extensions/mcp'),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.skill,
              title: 'Skills',
              subtitle: skillsSubtitle,
              onTap: () => context.push('/settings/extensions/skills'),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.webSearch,
              title: '网页搜索',
              subtitle: searchSubtitle,
              onTap: () => context.push('/settings/web-search'),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-ui-perception'),
              icon: QiaoyueIcons.widget,
              title: '界面状态感知',
              subtitle: uiPerceptionEnabled ? '已开启 · 生成式界面交互状态' : '已关闭',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('settings-ui-perception-switch'),
                value: uiPerceptionEnabled,
                onChanged: _savingUiPerception
                    ? null
                    : (next) => unawaited(_toggleUiPerception(next)),
              ),
              onTap: _savingUiPerception
                  ? null
                  : () => unawaited(_toggleUiPerception(!uiPerceptionEnabled)),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '记忆'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('settings-personalization'),
              icon: QiaoyueIcons.memory,
              title: '个性化与记忆',
              subtitle: personalizationSubtitle,
              trailing: personalizationTrailing,
              onTap: () => context.push('/settings/personalization'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '通用'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.appearance,
              title: '外观',
              trailingText: themeModeLabel(themeMode),
              onTap: () => context.push('/settings/appearance'),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-generating-send-mode'),
              icon: generatingSendModeIcon(generatingSendMode),
              title: '生成中发送方式',
              subtitle: generatingSendMode.shortLabel,
              onTap: () => unawaited(showGeneratingSendModeSheet(context, ref)),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-input-text-animation'),
              icon: QiaoyueIcons.inputMotion,
              title: '输入框文字动画',
              subtitle: systemReducedMotion ? '系统已开启减少动态效果' : null,
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('settings-input-text-animation-switch'),
                value: inputTextAnimationEnabled,
                onChanged: _savingInputTextAnimation
                    ? null
                    : (next) => unawaited(_toggleInputTextAnimation(next)),
              ),
              onTap: _savingInputTextAnimation
                  ? null
                  : () => unawaited(
                      _toggleInputTextAnimation(!inputTextAnimationEnabled),
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-generation-speed-display'),
              icon: QiaoyueIcons.gauge,
              title: '显示生成速度',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('settings-generation-speed-display-switch'),
                value: generationSpeedDisplayEnabled,
                onChanged: _savingGenerationSpeedDisplay
                    ? null
                    : (next) => unawaited(_toggleGenerationSpeedDisplay(next)),
              ),
              onTap: _savingGenerationSpeedDisplay
                  ? null
                  : () => unawaited(
                      _toggleGenerationSpeedDisplay(
                        !generationSpeedDisplayEnabled,
                      ),
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-predictive-back'),
              icon: QiaoyueIcons.gesture,
              title: '返回手势预测',
              subtitle: systemReducedMotion
                  ? '系统已开启减少动态效果'
                  : (settingsPredictiveBackEnabled
                        ? '设置与助手页 · 拖动缩略预览'
                        : '设置与助手页 · 松手水平退出'),
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('settings-predictive-back-switch'),
                value: settingsPredictiveBackEnabled,
                onChanged: _savingPredictiveBack
                    ? null
                    : (next) => unawaited(_togglePredictiveBack(next)),
              ),
              onTap: _savingPredictiveBack
                  ? null
                  : () => unawaited(
                      _togglePredictiveBack(!settingsPredictiveBackEnabled),
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('settings-browser-clear-data'),
              icon: QiaoyueIcons.cookie,
              title: '浏览数据',
              subtitle: 'Cookie、站点存储与缓存',
              onTap: () => unawaited(showBrowserClearDataSheet(context, ref)),
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.note,
              title: '关于相月',
              trailingText: '1.0.0 预览版',
              onTap: () => context.push('/settings/appearance'),
            ),
          ],
        ),
      ],
    );
  }
}
