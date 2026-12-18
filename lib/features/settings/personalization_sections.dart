import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../chat/context/request_debug_store.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../memory/memory_embedding_service.dart';

String memoryWriteApprovalLabel(ToolPolicy policy) => switch (policy) {
  ToolPolicy.allow => '自动允许',
  ToolPolicy.ask => '写入前确认',
  ToolPolicy.deny => '禁止模型写入',
};

/// 撤权与隐私收紧即时联动：
/// 当个性化总开关、长期记忆、自动整理、写入权限、历史回忆或语义向量权限被关闭/收窄时，
/// 立即取消在途整理任务与计时器、失效向量缓存并取消在途向量请求、清空内存请求调试正文。
Future<void> applyPersonalizationRevocationSideEffects(
  WidgetRef ref, {
  required GlobalPersonalizationSettings previous,
  required GlobalPersonalizationSettings saved,
}) async {
  final pausedPersonalization =
      previous.personalizationEnabled && !saved.personalizationEnabled;
  final disabledMemory = previous.memoryEnabled && !saved.memoryEnabled;
  final disabledWrite =
      !previous.memoryWriteDisabled && saved.memoryWriteDisabled;
  final narrowedWriteToNone =
      previous.memoryWriteScope != MemoryAccessScope.none &&
      saved.memoryWriteScope == MemoryAccessScope.none;
  final turnedOffDreaming =
      (previous.dreaming.enabled && !saved.dreaming.enabled) ||
      (previous.dreaming.updateMode != MemoryUpdateMode.explicitOnly &&
          saved.dreaming.updateMode == MemoryUpdateMode.explicitOnly) ||
      pausedPersonalization ||
      disabledMemory ||
      disabledWrite ||
      narrowedWriteToNone;

  if (turnedOffDreaming) {
    final consolidationRepo = await ref.read(
      memoryConsolidationRepositoryProvider.future,
    );
    await consolidationRepo.cancelPendingJobs(reason: '自动记忆整理已关闭或写入权限已收紧');
    if (ref.exists(dreamingSchedulerProvider)) {
      final scheduler = ref.read(dreamingSchedulerProvider).asData?.value;
      await scheduler?.onDreamingDisabled();
    }
  }

  final embeddingRevokedOrDisabled =
      pausedPersonalization ||
      disabledMemory ||
      (previous.semanticHybridEnabled && !saved.semanticHybridEnabled) ||
      saved.memoryReadScope.index < previous.memoryReadScope.index ||
      saved.embeddingAuthorization.configVersion !=
          previous.embeddingAuthorization.configVersion ||
      (previous.embeddingAuthorization.authorized &&
          !saved.embeddingAuthorization.authorized);

  if (embeddingRevokedOrDisabled &&
      ref.exists(memoryEmbeddingServiceProvider)) {
    final embedding = ref.read(memoryEmbeddingServiceProvider).asData?.value;
    embedding?.invalidateCacheAndCancelPending(
      reason: 'personalization_permission_revoked',
    );
  }

  final anyTightened =
      turnedOffDreaming ||
      embeddingRevokedOrDisabled ||
      (previous.proactiveInjectionEnabled &&
          !saved.proactiveInjectionEnabled) ||
      (previous.recall.recentConversationsEnabled &&
          !saved.recall.recentConversationsEnabled) ||
      (previous.recall.crossConversationSearchEnabled &&
          !saved.recall.crossConversationSearchEnabled) ||
      saved.memoryWriteScope.index < previous.memoryWriteScope.index ||
      (previous.memoryWriteApproval != ToolPolicy.deny &&
          saved.memoryWriteApproval == ToolPolicy.deny);

  if (anyTightened && ref.exists(requestDebugStoreProvider)) {
    ref.read(requestDebugStoreProvider.notifier).onPermissionOrPrivacyRevoked();
  }
}

/// 首页模块 2：自定义指令与紧凑可选基础风格（语言 / 详略 / 语气）。
class PersonalizationStyleSection extends StatelessWidget {
  const PersonalizationStyleSection({
    required this.instructionsController,
    required this.preferences,
    required this.enabled,
    required this.onInstructionsChanged,
    required this.onPreferencesChanged,
    super.key,
  });

  final TextEditingController instructionsController;
  final UserPreferences preferences;
  final bool enabled;
  final VoidCallback onInstructionsChanged;
  final ValueChanged<UserPreferences> onPreferencesChanged;

  Future<void> _pickLanguage(BuildContext context) async {
    const presets = ['', '简体中文', '繁體中文', 'English', '日本語'];
    final customController = TextEditingController(
      text: presets.contains(preferences.preferredLanguage.trim())
          ? ''
          : preferences.preferredLanguage.trim(),
    );
    final chosen = await showAppOptionSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => AppSheet(
        title: '首选语言',
        fitContent: true,
        scrollableChild: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QiaoyueGroupedCard(
              children: [
                for (final lang in presets)
                  QiaoyueSettingsRow(
                    title: lang.isEmpty ? '跟随对话' : lang,
                    showChevron: false,
                    trailing: preferences.preferredLanguage.trim() == lang
                        ? QiaoyueIcon(
                            QiaoyueIcons.confirm,
                            size: 16,
                            color: sheetContext.qy.accent,
                          )
                        : null,
                    onTap: () => Navigator.pop(sheetContext, lang),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: customController,
                    decoration: const InputDecoration(hintText: '其他语言'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: AppControlStyle.inkPrimary(
                    sheetContext,
                    compact: true,
                  ),
                  onPressed: () =>
                      Navigator.pop(sheetContext, customController.text.trim()),
                  child: const Text('应用'),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    customController.dispose();
    if (chosen == null) return;
    onPreferencesChanged(preferences.copyWith(preferredLanguage: chosen));
  }

  Future<void> _pickVerbosity(BuildContext context) async {
    final chosen = await showAppOptionSheet<ResponseVerbosity>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => AppSheet(
        title: '回复详略',
        fitContent: true,
        scrollableChild: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: QiaoyueGroupedCard(
            children: [
              for (final item in ResponseVerbosity.values)
                QiaoyueSettingsRow(
                  title: item.label,
                  subtitle: item.description,
                  showChevron: false,
                  trailing: preferences.verbosity == item
                      ? QiaoyueIcon(
                          QiaoyueIcons.confirm,
                          size: 16,
                          color: sheetContext.qy.accent,
                        )
                      : null,
                  onTap: () => Navigator.pop(sheetContext, item),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null) return;
    onPreferencesChanged(preferences.copyWith(verbosity: chosen));
  }

  Future<void> _pickTone(BuildContext context) async {
    final chosen = await showAppOptionSheet<CommunicationTone>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => AppSheet(
        title: '交流语气',
        fitContent: true,
        scrollableChild: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: QiaoyueGroupedCard(
            children: [
              for (final item in CommunicationTone.values)
                QiaoyueSettingsRow(
                  title: item.label,
                  subtitle: item.description,
                  showChevron: false,
                  trailing: preferences.tone == item
                      ? QiaoyueIcon(
                          QiaoyueIcons.confirm,
                          size: 16,
                          color: sheetContext.qy.accent,
                        )
                      : null,
                  onTap: () => Navigator.pop(sheetContext, item),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null) return;
    onPreferencesChanged(preferences.copyWith(tone: chosen));
  }

  @override
  Widget build(BuildContext context) {
    final langLabel = preferences.preferredLanguage.trim().isEmpty
        ? '跟随对话'
        : preferences.preferredLanguage.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '自定义指令与风格'),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('personalization-instructions'),
          controller: instructionsController,
          enabled: enabled,
          minLines: 2,
          maxLines: 6,
          onChanged: (_) => onInstructionsChanged(),
          decoration: const InputDecoration(hintText: '希望相月长期遵循的自定义指令，留空不设置'),
        ),
        const SizedBox(height: 10),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-style-language'),
              title: '首选语言',
              trailingText: langLabel,
              onTap: enabled ? () => _pickLanguage(context) : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-style-verbosity'),
              title: '回复详略',
              trailingText: preferences.verbosity.label,
              onTap: enabled ? () => _pickVerbosity(context) : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-style-tone'),
              title: '交流语气',
              trailingText: preferences.tone.label,
              onTap: enabled ? () => _pickTone(context) : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// 首页模块 3：长期记忆与历史聊天核心开关 + 记忆更新方式三档 + 迁移提示横幅。
class PersonalizationMemoryCoreSection extends StatelessWidget {
  const PersonalizationMemoryCoreSection({
    required this.settings,
    required this.enabled,
    required this.onChanged,
    required this.onSwitchToAutoUpdate,
    required this.onDismissMigrationBanner,
    super.key,
  });

  final GlobalPersonalizationSettings settings;
  final bool enabled;
  final ValueChanged<GlobalPersonalizationSettings> onChanged;
  final VoidCallback onSwitchToAutoUpdate;
  final VoidCallback onDismissMigrationBanner;

  @override
  Widget build(BuildContext context) {
    final recall = settings.recall;
    final historyOn =
        recall.recentConversationsEnabled ||
        recall.crossConversationSearchEnabled;
    final String? historySubtitle;
    if (recall.recentConversationsEnabled &&
        !recall.crossConversationSearchEnabled) {
      historySubtitle = '仅近期会话概览';
    } else if (!recall.recentConversationsEnabled &&
        recall.crossConversationSearchEnabled) {
      historySubtitle = '仅跨会话检索工具';
    } else {
      historySubtitle = null;
    }

    final memoryActive = enabled && settings.memoryEnabled;
    final canConfigureUpdateMode =
        memoryActive && !settings.memoryWriteDisabled;
    final showMigrationBanner =
        canConfigureUpdateMode &&
        settings.dreaming.migratedFromBlockedAutoWrite &&
        settings.dreaming.updateMode == MemoryUpdateMode.confirmBeforeUpdate;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '长期记忆与历史聊天'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-memory-enabled'),
              icon: QiaoyueIcons.memory,
              title: '参考已保存记忆',
              subtitle: settings.memoryWriteDisabled
                  ? '已开启写入禁令（仅读取）'
                  : (settings.memoryReadScope !=
                            MemoryAccessScope.assistantProjectAndGlobal
                        ? '读取范围：${settings.memoryReadScope.label}'
                        : null),
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.memoryEnabled,
                onChanged: enabled
                    ? (v) => onChanged(settings.copyWith(memoryEnabled: v))
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(memoryEnabled: !settings.memoryEnabled),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-history-recall'),
              icon: QiaoyueIcons.conversation,
              title: '参考历史聊天',
              subtitle: historySubtitle,
              showChevron: false,
              trailing: AppElasticSwitch(
                value: historyOn,
                onChanged: enabled
                    ? (v) => onChanged(
                        settings.copyWith(
                          recall: recall.copyWith(
                            recentConversationsEnabled: v,
                            crossConversationSearchEnabled: v,
                          ),
                        ),
                      )
                    : null,
              ),
              onTap: enabled
                  ? () {
                      final next = !historyOn;
                      onChanged(
                        settings.copyWith(
                          recall: recall.copyWith(
                            recentConversationsEnabled: next,
                            crossConversationSearchEnabled: next,
                          ),
                        ),
                      );
                    }
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('记忆更新方式')),
            if (settings.memoryWriteDisabled)
              const QiaoyueStatusPill(
                label: '已禁止写入',
                tone: QiaoyuePillTone.warning,
                showDot: false,
              )
            else if (settings.dreaming.updateMode ==
                MemoryUpdateMode.autoUpdate)
              const QiaoyueStatusPill(
                label: '推荐',
                tone: QiaoyuePillTone.ready,
                showDot: false,
              ),
          ],
        ),
        QiaoyueSegmentedControl<MemoryUpdateMode>(
          key: const ValueKey('personalization-memory-update-mode'),
          value: settings.memoryWriteDisabled
              ? MemoryUpdateMode.explicitOnly
              : settings.dreaming.updateMode,
          options: const [
            (value: MemoryUpdateMode.autoUpdate, label: '自动更新'),
            (value: MemoryUpdateMode.confirmBeforeUpdate, label: '更新前确认'),
            (value: MemoryUpdateMode.explicitOnly, label: '仅明确要求'),
          ],
          onChanged: canConfigureUpdateMode
              ? (mode) => onChanged(
                  settings.copyWith(
                    dreaming: settings.dreaming.copyWith(
                      updateMode: mode,
                      migratedFromBlockedAutoWrite:
                          mode == MemoryUpdateMode.autoUpdate
                          ? false
                          : settings.dreaming.migratedFromBlockedAutoWrite,
                    ),
                  ),
                )
              : null,
        ),
        if (showMigrationBanner) ...[
          const SizedBox(height: 10),
          QiaoyueStatusBanner(
            key: const ValueKey('personalization-auto-update-migration-banner'),
            icon: QiaoyueIcons.summarize,
            title: '可一键切回自动更新',
            message: '旧配置曾受审批限制保持「更新前确认」，现在后台更新已与主会话审批解耦。',
            tone: QiaoyuePillTone.progress,
            action: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton(
                  key: const ValueKey('personalization-switch-auto-update'),
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: onSwitchToAutoUpdate,
                  child: const Text('切回自动更新'),
                ),
                TextButton(
                  key: const ValueKey('personalization-dismiss-migration'),
                  onPressed: onDismissMigrationBanner,
                  child: const Text('忽略'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
