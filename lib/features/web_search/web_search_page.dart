import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/web_search_settings.dart';
import 'web_search_controller.dart';

/// 巧月网页搜索设置页（严格对应 Set-Web-Search.dc.html）：
/// 左侧圆圈单选默认服务 + 右侧箭头编辑服务 + 步进器调节返回来源数 + 添加搜索服务按钮。
class WebSearchPage extends ConsumerWidget {
  const WebSearchPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(webSearchControllerProvider)
      .when(
        skipLoadingOnReload: true,
        data: (state) => _WebSearchSettingsView(state: state),
        loading: () => const AppScaffold(
          title: '网页搜索',
          body: Center(child: AppLoadingIndicator()),
        ),
        error: (error, _) => AppScaffold(
          title: '网页搜索',
          body: AppEmptyState(
            icon: LucideIcons.circleAlert,
            title: '无法读取配置',
            message: error is Failure ? error.userMessage : '搜索配置读取失败',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () => ref.invalidate(webSearchControllerProvider),
              icon: const Icon(LucideIcons.rotateCw, size: 16),
              label: const Text('重试'),
            ),
          ),
        ),
      );
}

class _WebSearchSettingsView extends ConsumerStatefulWidget {
  const _WebSearchSettingsView({required this.state});
  final WebSearchState state;

  @override
  ConsumerState<_WebSearchSettingsView> createState() =>
      _WebSearchSettingsViewState();
}

class _WebSearchSettingsViewState
    extends ConsumerState<_WebSearchSettingsView> {
  String? _error;

  Future<void> _select(String id) async {
    if (widget.state.busy) return;
    setState(() => _error = null);
    try {
      await ref.read(webSearchControllerProvider.notifier).select(id);
    } on Failure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: const Text('搜索服务选择失败')));
      }
    }
  }

  Future<void> _stepMaxResults(int delta) async {
    if (widget.state.busy) return;
    final current = widget.state.settings.maxResults;
    final next = (current + delta).clamp(1, 20);
    if (next == current) return;
    setState(() => _error = null);
    try {
      await ref
          .read(webSearchControllerProvider.notifier)
          .saveOptions(
            widget.state.settings.copyWith(
              searchEnabled: true,
              fetchEnabled: true,
              maxResults: next,
            ),
          );
    } on Failure catch (error) {
      if (mounted) setState(() => _error = error.userMessage);
    } on Object {
      if (mounted) setState(() => _error = '搜索设置保存失败');
    }
  }

  String _profileSubtitle(WebSearchProfile profile) {
    if (profile.deleting) return '删除未完成，进入后重试';
    final parts = <String>[];
    if (profile.resolvedModel.isNotEmpty) {
      parts.add(profile.resolvedModel);
    } else if (profile.baseUrl.isNotEmpty) {
      final host = Uri.tryParse(profile.baseUrl)?.host;
      parts.add(host != null && host.isNotEmpty ? host : profile.baseUrl);
    }
    if (!profile.kind.requiresKey) {
      parts.add('免密钥');
    } else {
      parts.add(profile.kind.label);
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final state = widget.state;
    final profiles = state.settings.profiles;
    final maxResults = state.settings.maxResults;

    return AppScaffold(
      title: '网页搜索',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          const QiaoyueSectionHeader(title: '默认搜索服务'),
          const SizedBox(height: 8),
          if (profiles.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.panelAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                children: [
                  Text(
                    '尚未配置搜索服务',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '添加至少一个搜索服务后即可开启网页检索。',
                    style: TextStyle(fontSize: 13, color: qy.ink2),
                  ),
                ],
              ),
            )
          else
            QiaoyueGroupedCard(
              children: [
                for (final profile in profiles)
                  _WebSearchProfileRow(
                    profile: profile,
                    subtitle: _profileSubtitle(profile),
                    selected: profile.id == state.settings.selectedProfileId,
                    busy: state.busy,
                    onSelect: () => _select(profile.id),
                    onEdit: () =>
                        context.push('/settings/web-search/${profile.id}'),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '点左侧圆圈设为默认，点右侧箭头编辑服务。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '搜索参数'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '返回来源数',
                              style: TextStyle(
                                fontSize: 15,
                                height: 22 / 15,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '每次搜索交给助手的网页数，1–20',
                              style: TextStyle(
                                fontSize: 13,
                                height: 18 / 13,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _StepperButton(
                            label: '−',
                            tooltip: '减少返回来源数',
                            enabled: !state.busy && maxResults > 1,
                            onTap: () => _stepMaxResults(-1),
                          ),
                          SizedBox(
                            width: 36,
                            child: Text(
                              '$maxResults',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                                fontFeatures: QiaoyueTypography.tabularFeatures,
                              ),
                            ),
                          ),
                          _StepperButton(
                            label: '+',
                            tooltip: '增加返回来源数',
                            enabled: !state.busy && maxResults < 20,
                            onTap: () => _stepMaxResults(1),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            QiaoyueStatusBanner(
              icon: LucideIcons.circleAlert,
              title: _error!,
              tone: QiaoyuePillTone.warning,
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: AppControlStyle.secondaryOutlined(context),
              onPressed: state.busy
                  ? null
                  : () => context.push('/settings/web-search/new'),
              icon: const Icon(LucideIcons.plus, size: 17),
              label: const Text('添加搜索服务'),
            ),
          ),
        ],
      ),
    );
  }
}

class _WebSearchProfileRow extends StatelessWidget {
  const _WebSearchProfileRow({
    required this.profile,
    required this.subtitle,
    required this.selected,
    required this.busy,
    required this.onSelect,
    required this.onEdit,
  });

  final WebSearchProfile profile;
  final String subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final canSelect = !busy && !profile.deleting;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              selected: selected,
              label: '设为默认搜索服务 ${profile.name}',
              child: InkWell(
                onTap: canSelect ? onSelect : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                  child: Row(
                    children: [
                      Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: qy.surface,
                          border: Border.all(
                            color: selected ? qy.ink : qy.outline,
                            width: selected ? 6 : 2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              profile.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 22 / 15,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                height: 18 / 13,
                                color: profile.deleting ? qy.err : qy.ink2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '编辑 ${profile.name}',
            onPressed: busy ? null : onEdit,
            icon: Icon(LucideIcons.chevronRight, size: 18, color: qy.ink2),
          ),
        ],
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: Material(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: enabled ? qy.ink : qy.ink2.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
