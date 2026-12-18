import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/error/provider_error.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/datasources/remote/models_dev_client.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/presets/provider_preset.dart';
import 'provider_logo.dart';
import 'provider_native_search_section.dart';
import 'provider_ui.dart';
import '../../core/widgets/icons/icons.dart';

/// 服务商与模型总览（`/settings/providers`），遵循巧月分组列表规范。
class ProvidersPage extends ConsumerStatefulWidget {
  const ProvidersPage({super.key});

  @override
  ConsumerState<ProvidersPage> createState() => _ProvidersPageState();
}

class _ProvidersPageState extends ConsumerState<ProvidersPage> {
  final _searchController = TextEditingController();
  bool _refreshingCatalog = false;
  CancelToken? _catalogCancellation;
  final Set<String> _togglingNativeSearchIds = {};

  @override
  void dispose() {
    _catalogCancellation?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _addProvider() => context.push('/settings/providers/new');

  Future<void> _toggleNativeSearch(ProviderProfile profile, bool next) async {
    if (_togglingNativeSearchIds.contains(profile.id)) return;
    var nextConfig = profile.gatewayConfig.nativeSearch.copyWith(enabled: next);
    if (next) {
      final resolved = resolveNativeSearch(
        protocol: profile.protocol,
        presetId: profile.presetId,
        baseUrl: profile.baseUrl,
        config: nextConfig,
      );
      if (resolved == null) {
        final chosen = await showNativeSearchStrategySheet(
          context: context,
          protocol: profile.protocol,
        );
        if (!mounted || chosen == null) return;
        nextConfig = nextConfig.copyWith(enabled: true, strategy: chosen);
      }
    }
    setState(() => _togglingNativeSearchIds.add(profile.id));
    final messenger = ScaffoldMessenger.of(context);
    try {
      final repo = await ref.read(providerProfileRepositoryProvider.future);
      await repo.saveProfile(
        profile.copyWith(
          gatewayConfig: profile.gatewayConfig.copyWith(
            nativeSearch: nextConfig,
          ),
        ),
      );
    } on Failure catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    } on Object {
      if (!mounted) return;
      messenger.showSnackBar(buildAppSnackBar(content: const Text('更新原生搜索失败')));
    } finally {
      if (mounted) {
        setState(() => _togglingNativeSearchIds.remove(profile.id));
      }
    }
  }

  Future<void> _refreshCatalog() async {
    if (_refreshingCatalog) return;
    setState(() => _refreshingCatalog = true);
    final cancellation = CancelToken();
    _catalogCancellation = cancellation;
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      if (ref.read(modelCatalogCacheProvider).hasError) {
        ref.invalidate(modelCatalogCacheProvider);
      }
      final cache = await ref.read(modelCatalogCacheProvider.future);
      if (!mounted) return;
      final etag = (await cache.read())?.etag;
      if (!mounted) return;
      final result = await ref
          .read(modelsDevClientProvider)
          .fetch(etag: etag, cancelToken: cancellation);
      if (!mounted) return;
      switch (result) {
        case ModelsDevNotModified():
          messenger.showSnackBar(
            buildAppSnackBar(content: const Text('模型目录已是最新')),
          );
        case ModelsDevFetched(:final catalog, :final etag):
          await cache.write(CachedModelCatalog(catalog: catalog, etag: etag));
          container.invalidate(modelCatalogProvider);
          if (!mounted) return;
          messenger.showSnackBar(
            buildAppSnackBar(
              content: Text(
                '模型目录已更新（${catalog.providers.length} 个服务商 / '
                '${catalog.modelCount} 个模型）',
              ),
            ),
          );
      }
    } on ProviderError catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    } on Failure catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    } on Object {
      if (!mounted) return;
      messenger.showSnackBar(buildAppSnackBar(content: const Text('模型目录更新失败')));
    } finally {
      _catalogCancellation = null;
      if (mounted) setState(() => _refreshingCatalog = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profilesAsync = ref.watch(providerProfilesProvider);
    final catalog = ref.watch(modelCatalogProvider);
    return AppScaffold(
      title: '服务商与模型',
      actions: [
        IconButton(
          tooltip: '新增服务商',
          onPressed: _addProvider,
          icon: const QiaoyueIcon(QiaoyueIcons.add),
        ),
      ],
      bottomBar: AppBottomBar(
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 688),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('add-provider'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: _addProvider,
                icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
                label: const Text('新增服务商'),
              ),
            ),
          ),
        ),
      ),
      body: profilesAsync.when(
        skipLoadingOnReload: true,
        data: (profiles) => profiles.isEmpty
            ? AppEmptyState(
                title: '还没有服务商',
                message: '添加服务商并填入 API Key 后，即可在聊天中选择模型。',
                action: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CatalogBar(
                      catalog: catalog,
                      refreshing: _refreshingCatalog,
                      onRefresh: _refreshCatalog,
                    ),
                  ],
                ),
              )
            : _buildProfiles(profiles, catalog),
        loading: () => const SettingsLoading('正在读取服务商'),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.offline,
          title: '无法读取服务商',
          message: error is Failure ? error.userMessage : '读取本机配置失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(providerProfilesProvider),
            icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
            label: const Text('重试'),
          ),
        ),
      ),
    );
  }

  Widget _buildProfiles(
    List<ProviderProfile> profiles,
    AsyncValue<ModelCatalog> catalog,
  ) {
    final qy = context.qy;
    final query = _searchController.text.trim().toLowerCase();
    final filtered = profiles.where((profile) {
      return [
        profile.name,
        profile.baseUrl,
        presetById(profile.presetId).name,
        ProviderUi.protocolLabel(profile.protocol),
        ...profile.models.map((model) => model.id),
        ?profile.defaultModel,
      ].any((value) => value.toLowerCase().contains(query));
    }).toList();

    final modelCount = profiles.fold<int>(
      0,
      (count, profile) =>
          count +
          profile.models.map((model) => model.id).toSet().length +
          (profile.defaultModel != null &&
                  profile.models.every(
                    (model) => model.id != profile.defaultModel,
                  )
              ? 1
              : 0),
    );

    return settingsListView(
      key: const ValueKey('providers-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        QiaoyueSearchBar(
          key: const ValueKey('provider-search'),
          controller: _searchController,
          hintText: '搜索服务商或模型',
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        _CatalogBar(
          catalog: catalog,
          refreshing: _refreshingCatalog,
          onRefresh: _refreshCatalog,
        ),
        const SizedBox(height: 20),
        QiaoyueSectionHeader(
          title: query.isEmpty
              ? '已添加 · ${profiles.length}（$modelCount 个模型）'
              : '搜索结果 · ${filtered.length}',
          key: const ValueKey('provider-counts'),
        ),
        const SizedBox(height: 8),
        if (filtered.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: qy.line),
            ),
            child: Column(
              children: [
                Text(
                  '没有匹配的服务商',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => setState(_searchController.clear),
                  child: const Text('显示全部服务商'),
                ),
              ],
            ),
          )
        else
          QiaoyueGroupedCard(
            children: [
              for (final profile in filtered)
                _ProfileRow(
                  profile: profile,
                  togglingNativeSearch: _togglingNativeSearchIds.contains(
                    profile.id,
                  ),
                  onTap: () =>
                      context.push('/settings/providers/${profile.id}'),
                  onToggleNativeSearch: (value) =>
                      _toggleNativeSearch(profile, value),
                ),
            ],
          ),
      ],
    );
  }
}

class _CatalogBar extends StatelessWidget {
  const _CatalogBar({
    required this.catalog,
    required this.refreshing,
    required this.onRefresh,
  });

  final AsyncValue<ModelCatalog> catalog;
  final bool refreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.refresh, size: 15, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _catalogStatus(catalog),
              key: const ValueKey('model-catalog-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: qy.ink2),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: const ValueKey('refresh-model-catalog'),
            onTap: refreshing ? null : onRefresh,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: refreshing
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: qy.ink,
                      ),
                    )
                  : Text(
                      '检查更新',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

String _catalogStatus(AsyncValue<ModelCatalog> catalog) {
  final value = catalog.value;
  if (catalog.hasError || value?.modelCount == 0) {
    return '模型目录 · 本地默认';
  }
  if (value == null) return '模型目录 · 读取中';
  final fetchedAt = value.fetchedAt?.toLocal();
  if (fetchedAt == null) return '模型目录 · 内置快照';
  String two(int part) => part.toString().padLeft(2, '0');
  return '模型目录 · 更新于 ${fetchedAt.month} 月 ${fetchedAt.day} 日 '
      '${two(fetchedAt.hour)}:${two(fetchedAt.minute)}';
}

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.profile,
    required this.togglingNativeSearch,
    required this.onTap,
    required this.onToggleNativeSearch,
  });

  final ProviderProfile profile;
  final bool togglingNativeSearch;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggleNativeSearch;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final totalCount =
        profile.models.map((model) => model.id).toSet().length +
        (profile.defaultModel != null &&
                profile.models.every(
                  (model) => model.id != profile.defaultModel,
                )
            ? 1
            : 0);
    final enabledCount = profile.models.where((m) => m.enabled).length;
    final protocol = ProviderUi.protocolLabel(profile.protocol);
    final subtitle = profile.requiresKey
        ? '$protocol · 启用 $enabledCount / $totalCount 个模型'
        : '$protocol · 无需 API Key · $totalCount 个模型';

    final nativeSearch = profile.gatewayConfig.nativeSearch;
    final showNativeToggle =
        profile.presetId != 'ollama' || nativeSearch.enabled;
    final resolved = resolveNativeSearch(
      protocol: profile.protocol,
      presetId: profile.presetId,
      baseUrl: profile.baseUrl,
      config: nativeSearch,
    );
    final inferred = inferNativeSearchStrategy(
      protocol: profile.protocol,
      presetId: profile.presetId,
      baseUrl: profile.baseUrl,
    );
    final strategyLabel = resolved?.strategy.shortLabel ?? inferred?.shortLabel;

    final row = QiaoyueSettingsRow(
      key: ValueKey('provider-${profile.id}'),
      leading: ProviderLogo(presetId: profile.presetId, size: 36, logoSize: 20),
      title: profile.name,
      subtitle: subtitle,
      trailing: totalCount == 0 || enabledCount == 0
          ? const QiaoyueStatusPill(
              label: '已停用',
              tone: QiaoyuePillTone.neutral,
              showDot: false,
            )
          : const QiaoyueStatusPill(label: '已就绪', tone: QiaoyuePillTone.ready),
      onTap: onTap,
    );

    if (!showNativeToggle) return row;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
          child: Row(
            children: [
              QiaoyueIcon(
                QiaoyueIcons.webSearch,
                size: 14,
                color: nativeSearch.enabled ? qy.accent : qy.ink2,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  strategyLabel != null ? '原生搜索 · $strategyLabel' : '原生搜索',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    color: nativeSearch.enabled ? qy.ink : qy.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              AppElasticSwitch(
                key: ValueKey('provider-native-search-${profile.id}'),
                value: nativeSearch.enabled,
                onChanged: togglingNativeSearch ? null : onToggleNativeSearch,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
