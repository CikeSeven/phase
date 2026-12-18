import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_choice_chip.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/memory_vector_codec.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/model_cost.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/personalization.dart';
import '../../data/models/provider_profile.dart';
import '../../data/repositories/memory_repository.dart';
import '../memory/memory_embedding_service.dart';

/// 脱敏展示服务端点（剥离凭据、查询参数与片段）。
String redactEndpointForDisplay(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (trimmed.isEmpty) return '未配置端点';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return '自定义端点';
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}$port$path';
}

/// 估算一组文本发送给向量模型的 Token 数（与 `MemoryEmbeddingService` 同口径，纯本地零出站）。
int estimateEmbeddingTextsTokens(Iterable<String> inputs) {
  var total = 0;
  for (final text in inputs) {
    if (text.isEmpty) continue;
    var cjkCount = 0;
    var asciiCount = 0;
    var otherCount = 0;
    for (final rune in text.runes) {
      if (rune < 0x80) {
        asciiCount++;
      } else if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
          (rune >= 0x3400 && rune <= 0x4DBF) ||
          (rune >= 0x3000 && rune <= 0x30FF) ||
          (rune >= 0xFF00 && rune <= 0xFFEF)) {
        cjkCount++;
      } else {
        otherCount++;
      }
    }
    total += math.max(
      1,
      (asciiCount / 4.0).ceil() +
          (cjkCount * 0.85).ceil() +
          (otherCount * 0.75).ceil(),
    );
  }
  return total;
}

/// 本地估算缺失记忆的历史回填条数、Token 与参考费用（纯本地只读，零出站）。
({
  int missingCount,
  int estimatedTokens,
  double estimatedCostUsd,
  bool usedFallbackRate,
})
estimateBackfillCostLocal({
  required List<MemoryEntry> allEntries,
  required Set<MemoryScopeType> scopes,
  required MemoryEmbeddingIndexCoverage? coverage,
  required ProviderProfile profile,
  required String modelId,
  required ModelCatalog? catalog,
}) {
  final now = DateTime.now();
  final modelKey = coverage?.activeModelKey;
  final activeDim = coverage?.activeDim;
  final missingInputs = <String>[];

  for (final entry in allEntries) {
    if (!entry.enabled || entry.isExpiredAt(now)) continue;
    if (!scopes.contains(entry.scopeType)) continue;
    final hasValid =
        modelKey != null &&
        modelKey.isNotEmpty &&
        entry.embeddingDim != null &&
        entry.embeddingDim! > 0 &&
        (activeDim == null || entry.embeddingDim == activeDim) &&
        entry.hasValidEmbeddingFor(
          modelKey: modelKey,
          dim: entry.embeddingDim!,
        );
    if (hasValid) continue;
    final input = normalizeMemoryEmbeddingInput(
      content: entry.content,
      topic: entry.topic,
    );
    if (input.isNotEmpty) missingInputs.add(input);
  }

  final tokens = estimateEmbeddingTextsTokens(missingInputs);
  if (tokens <= 0) {
    return (
      missingCount: 0,
      estimatedTokens: 0,
      estimatedCostUsd: 0.0,
      usedFallbackRate: false,
    );
  }
  final matched = catalog?.lookupCostMatch(
    presetId: profile.presetId,
    requestedModelId: modelId,
  );
  if (matched != null) {
    final rates = matched.cost.ratesForInputTokens(tokens);
    return (
      missingCount: missingInputs.length,
      estimatedTokens: tokens,
      estimatedCostUsd: (tokens * rates.input) / 1000000.0,
      usedFallbackRate: false,
    );
  }
  return (
    missingCount: missingInputs.length,
    estimatedTokens: tokens,
    estimatedCostUsd: (tokens * 0.15) / 1000000.0,
    usedFallbackRate: true,
  );
}

/// 弹出远端向量服务出站授权确认底板。
///
/// 明确披露接收方（服务商 + 脱敏端点指纹 + 模型 ID）、用途（仅用于语义向量检索）、
/// 出站数据范围（查询文本 / 新增记忆 / 作用域），并单独展示历史回填缺失条数与估算成本供独立选择。
Future<EmbeddingOutboundAuthorization?> showEmbeddingAuthorizationSheet(
  BuildContext context, {
  required ProviderProfile profile,
  required String modelId,
  required EmbeddingOutboundAuthorization current,
  required MemoryEmbeddingIndexCoverage? coverage,
}) => showAppOptionSheet<EmbeddingOutboundAuthorization>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => _EmbeddingAuthorizationSheet(
    profile: profile,
    modelId: modelId,
    current: current,
    coverage: coverage,
  ),
);

class _EmbeddingAuthorizationSheet extends ConsumerStatefulWidget {
  const _EmbeddingAuthorizationSheet({
    required this.profile,
    required this.modelId,
    required this.current,
    required this.coverage,
  });

  final ProviderProfile profile;
  final String modelId;
  final EmbeddingOutboundAuthorization current;
  final MemoryEmbeddingIndexCoverage? coverage;

  @override
  ConsumerState<_EmbeddingAuthorizationSheet> createState() =>
      _EmbeddingAuthorizationSheetState();
}

class _EmbeddingAuthorizationSheetState
    extends ConsumerState<_EmbeddingAuthorizationSheet> {
  late final String _endpointFingerprint = computeEndpointFingerprint(
    widget.profile.baseUrl,
  );
  late bool _allowQuery;
  late bool _allowNewMemory;
  late bool _allowBackfill;
  late Set<MemoryScopeType> _scopes;
  late double _dailyCostLimitUsd;
  late int _dailyTokenLimit;

  @override
  void initState() {
    super.initState();
    final matches = widget.current.matchesTarget(
      profileId: widget.profile.id,
      endpointFingerprint: _endpointFingerprint,
      modelId: widget.modelId,
    );
    if (matches) {
      _allowQuery = widget.current.allowQueryEmbedding;
      _allowNewMemory = widget.current.allowNewMemoryEmbedding;
      _allowBackfill = widget.current.allowHistoricalBackfill;
      _scopes = {...widget.current.authorizedScopes};
    } else {
      _allowQuery = true;
      _allowNewMemory = true;
      // 历史回填必须由用户单独勾选确认，不默认开启。
      _allowBackfill = false;
      _scopes = {
        MemoryScopeType.global,
        MemoryScopeType.assistant,
        MemoryScopeType.project,
      };
    }
    _dailyCostLimitUsd = widget.current.dailyCostLimitUsd;
    _dailyTokenLimit = widget.current.dailyTokenLimit;
  }

  bool get _canSubmit =>
      _scopes.isNotEmpty && (_allowQuery || _allowNewMemory || _allowBackfill);

  void _confirm() {
    if (!_canSubmit) return;
    final next = EmbeddingOutboundAuthorization(
      authorized: true,
      profileId: widget.profile.id,
      endpointFingerprint: _endpointFingerprint,
      modelId: widget.modelId,
      allowQueryEmbedding: _allowQuery,
      allowNewMemoryEmbedding: _allowNewMemory,
      allowHistoricalBackfill: _allowBackfill,
      authorizedScopes: Set.unmodifiable(_scopes),
      dailyCostLimitUsd: _dailyCostLimitUsd,
      dailyTokenLimit: _dailyTokenLimit,
      authorizedAt: DateTime.now(),
      configVersion: widget.current.configVersion + 1,
    );
    Navigator.pop(context, next);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final allEntries = ref.watch(memoriesProvider).value ?? const [];
    final catalog = ref.watch(modelCatalogProvider).value;
    final estimate = estimateBackfillCostLocal(
      allEntries: allEntries,
      scopes: _scopes,
      coverage: widget.coverage,
      profile: widget.profile,
      modelId: widget.modelId,
      catalog: catalog,
    );
    final redactedEndpoint = redactEndpointForDisplay(widget.profile.baseUrl);
    final costOptions = <double, String>{
      0.1: r'$0.10 / 天',
      0.2: r'$0.20 / 天',
      0.5: r'$0.50 / 天',
      1.0: r'$1.00 / 天',
      0.0: '不限费用',
    };
    final effectiveCostValue = costOptions.keys.firstWhere(
      (v) => (v - _dailyCostLimitUsd).abs() < 0.001,
      orElse: () => 0.2,
    );
    final tokenOptions = <int, String>{
      0: '不限',
      50000: '50,000 / 天',
      200000: '200,000 / 天',
      1000000: '1,000,000 / 天',
      if (!const [0, 50000, 200000, 1000000].contains(_dailyTokenLimit))
        _dailyTokenLimit: '$_dailyTokenLimit / 天',
    };

    return AppSheet(
      title: '向量服务出站授权',
      subtitle: '仅用于长期记忆语义向量检索，不参与对话生成',
      footer: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: AppControlStyle.secondaryOutlined(context),
              onPressed: () => Navigator.pop(context),
              child: const Text('暂不授权'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              key: const ValueKey('embedding-auth-confirm'),
              style: AppControlStyle.inkPrimary(context),
              onPressed: _canSubmit ? _confirm : null,
              child: const Text('确认授权'),
            ),
          ),
        ],
      ),
      child: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.l),
        children: [
          const QiaoyueSectionHeader(title: '接收方与用途'),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _InfoPair(label: '服务商', value: widget.profile.name),
                const SizedBox(height: 6),
                _InfoPair(
                  label: '端点',
                  value: '$redactedEndpoint\n指纹：$_endpointFingerprint',
                  mono: true,
                ),
                const SizedBox(height: 6),
                _InfoPair(label: '模型 ID', value: widget.modelId, mono: true),
                const SizedBox(height: 6),
                const _InfoPair(label: '用途', value: '仅用于语义向量检索'),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '出站数据范围'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('embedding-auth-query'),
                title: '发送检索查询文本',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _allowQuery,
                  onChanged: (v) => setState(() => _allowQuery = v),
                ),
                onTap: () => setState(() => _allowQuery = !_allowQuery),
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('embedding-auth-new-memory'),
                title: '发送后续新增与修改的记忆',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _allowNewMemory,
                  onChanged: (v) => setState(() => _allowNewMemory = v),
                ),
                onTap: () => setState(() => _allowNewMemory = !_allowNewMemory),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const QiaoyueFieldLabel('允许发送的记忆作用域'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final scope in MemoryScopeType.values)
                AppChoiceChip(
                  key: ValueKey('embedding-auth-scope-${scope.name}'),
                  label: scope.label,
                  selected: _scopes.contains(scope),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _scopes.add(scope);
                    } else {
                      _scopes.remove(scope);
                    }
                  }),
                ),
            ],
          ),
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '历史记忆回填（独立授权）'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('embedding-auth-backfill'),
                title: '允许历史记忆回填',
                subtitle: estimate.missingCount == 0
                    ? '所选作用域暂无待回填记忆'
                    : '预计回填 ${estimate.missingCount} 条 · 约 ${estimate.estimatedTokens} token（约 ${formatUsdCost(estimate.estimatedCostUsd)}${estimate.usedFallbackRate ? '，参考估算' : ''}）',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _allowBackfill,
                  onChanged: (v) => setState(() => _allowBackfill = v),
                ),
                onTap: () => setState(() => _allowBackfill = !_allowBackfill),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '向量服务每日预算'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const QiaoyueFieldLabel('每日费用上限'),
                    AppDropdown<double>(
                      label: '每日费用上限',
                      value: effectiveCostValue,
                      options: costOptions,
                      onChanged: (v) => setState(() => _dailyCostLimitUsd = v),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const QiaoyueFieldLabel('每日 Token 上限'),
                    AppDropdown<int>(
                      label: '每日 Token 上限',
                      value: _dailyTokenLimit,
                      options: tokenOptions,
                      onChanged: (v) => setState(() => _dailyTokenLimit = v),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 高级设置中的「语义混合检索与向量出站授权」管理区块（含独立回填控制与一键撤销）。
class EmbeddingAuthorizationSection extends ConsumerStatefulWidget {
  const EmbeddingAuthorizationSection({
    required this.settings,
    required this.enabled,
    required this.routing,
    required this.profiles,
    required this.onToggleSemanticHybrid,
    required this.onOpenModelRouting,
    required this.onAuthorizationSaved,
    required this.onAuthorizationRevoked,
    super.key,
  });

  final GlobalPersonalizationSettings settings;
  final bool enabled;
  final ModelRoutingConfig routing;
  final List<ProviderProfile> profiles;
  final ValueChanged<bool> onToggleSemanticHybrid;
  final VoidCallback onOpenModelRouting;
  final ValueChanged<EmbeddingOutboundAuthorization> onAuthorizationSaved;
  final VoidCallback onAuthorizationRevoked;

  @override
  ConsumerState<EmbeddingAuthorizationSection> createState() =>
      _EmbeddingAuthorizationSectionState();
}

class _EmbeddingAuthorizationSectionState
    extends ConsumerState<EmbeddingAuthorizationSection> {
  MemoryEmbeddingIndexCoverage? _coverage;
  bool _loadingCoverage = false;
  bool _backfilling = false;
  CancelToken? _backfillCancelToken;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshCoverage());
  }

  @override
  void didUpdateWidget(EmbeddingAuthorizationSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.routing.memoryEmbedding != widget.routing.memoryEmbedding ||
        oldWidget.routing.embeddingConfigVersion !=
            widget.routing.embeddingConfigVersion ||
        oldWidget.settings.embeddingAuthorization.configVersion !=
            widget.settings.embeddingAuthorization.configVersion) {
      unawaited(_refreshCoverage());
    }
  }

  @override
  void dispose() {
    _backfillCancelToken?.cancel('disposed');
    super.dispose();
  }

  Future<void> _refreshCoverage() async {
    if (_loadingCoverage) return;
    setState(() => _loadingCoverage = true);
    try {
      final service = await ref.read(memoryEmbeddingServiceProvider.future);
      final cov = await service.getIndexCoverage();
      if (mounted) {
        setState(() {
          _coverage = cov;
          _loadingCoverage = false;
        });
      }
    } on Object {
      if (mounted) setState(() => _loadingCoverage = false);
    }
  }

  Future<void> _handleToggleSemantic(
    bool next,
    ResolvedModelRole resolved,
  ) async {
    if (!next) {
      widget.onToggleSemanticHybrid(false);
      return;
    }
    final selection = resolved.selection;
    final supported =
        resolved.isResolved &&
        selection != null &&
        selection.profile.protocol != ApiProtocol.anthropicMessages;
    if (supported) {
      final fp = computeEndpointFingerprint(selection.profile.baseUrl);
      final matches = widget.settings.embeddingAuthorization.matchesTarget(
        profileId: selection.profile.id,
        endpointFingerprint: fp,
        modelId: selection.model,
      );
      if (!matches) {
        final granted = await showEmbeddingAuthorizationSheet(
          context,
          profile: selection.profile,
          modelId: selection.model,
          current: widget.settings.embeddingAuthorization,
          coverage: _coverage,
        );
        if (!mounted) return;
        if (granted != null) {
          widget.onAuthorizationSaved(granted);
        }
      }
    }
    if (mounted) {
      widget.onToggleSemanticHybrid(true);
    }
  }

  Future<void> _openAuthSheet(ProviderProfile profile, String modelId) async {
    await _refreshCoverage();
    if (!mounted) return;
    final granted = await showEmbeddingAuthorizationSheet(
      context,
      profile: profile,
      modelId: modelId,
      current: widget.settings.embeddingAuthorization,
      coverage: _coverage,
    );
    if (granted == null || !mounted) return;
    widget.onAuthorizationSaved(granted);
  }

  Future<void> _startBackfill() async {
    if (_backfilling) return;
    final token = CancelToken();
    setState(() {
      _backfilling = true;
      _backfillCancelToken = token;
    });
    try {
      final service = await ref.read(memoryEmbeddingServiceProvider.future);
      final res = await service.backfillMissingEmbeddings(
        scopes: widget.settings.embeddingAuthorization.authorizedScopes,
        cancelToken: token,
      );
      await _refreshCoverage();
      if (!mounted) return;
      final msg = res.cancelled
          ? '已取消回填（已完成 ${res.updated} 条）'
          : res.stoppedByBudget
          ? '已达今日向量预算上限（已回填 ${res.updated} 条）'
          : res.message ??
                '回填完成：更新 ${res.updated} 条${res.failed > 0 ? ' · 失败 ${res.failed} 条' : ''}';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '历史回填失败'),
          ),
        );
    } finally {
      if (mounted) {
        setState(() {
          _backfilling = false;
          _backfillCancelToken = null;
        });
      }
    }
  }

  void _cancelBackfill() {
    _backfillCancelToken?.cancel('user_cancelled');
  }

  Future<void> _revokeAuth() async {
    _cancelBackfill();
    widget.onAuthorizationRevoked();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final memoryActive = widget.enabled && widget.settings.memoryEnabled;
    final resolved = resolveModelRole(
      role: ModelRoutingRole.memoryEmbedding,
      routing: widget.routing,
      profiles: widget.profiles,
    );
    final selection = resolved.selection;
    final profile = selection?.profile;
    final modelId = selection?.model;
    final protocolSupported =
        profile != null && profile.protocol != ApiProtocol.anthropicMessages;
    final endpointFingerprint = profile == null
        ? null
        : computeEndpointFingerprint(profile.baseUrl);
    final auth = widget.settings.embeddingAuthorization;
    final matchesTarget =
        profile != null &&
        modelId != null &&
        endpointFingerprint != null &&
        auth.matchesTarget(
          profileId: profile.id,
          endpointFingerprint: endpointFingerprint,
          modelId: modelId,
        );

    final String routingSubtitle;
    if (widget.routing.memoryEmbedding == null) {
      routingSubtitle = '未绑定记忆向量模型（仅使用本地全文与词元检索）';
    } else if (resolved.isUnavailable) {
      routingSubtitle = resolved.unavailableReason ?? '所选向量模型不可用';
    } else if (!protocolSupported) {
      routingSubtitle = '${profile!.name} · 当前协议不支持向量接口';
    } else {
      routingSubtitle = '${profile.name} · $modelId';
    }

    final allEntries = ref.watch(memoriesProvider).value ?? const [];
    final catalog = ref.watch(modelCatalogProvider).value;
    final backfillEstimate =
        (profile != null && modelId != null && protocolSupported)
        ? estimateBackfillCostLocal(
            allEntries: allEntries,
            scopes: matchesTarget && auth.authorizedScopes.isNotEmpty
                ? auth.authorizedScopes
                : MemoryScopeType.values.toSet(),
            coverage: _coverage,
            profile: profile,
            modelId: modelId,
            catalog: catalog,
          )
        : null;

    final authStatusPill = !resolved.isResolved || profile == null
        ? const QiaoyueStatusPill(label: '未绑定', tone: QiaoyuePillTone.neutral)
        : !protocolSupported
        ? const QiaoyueStatusPill(label: '不支持', tone: QiaoyuePillTone.warning)
        : matchesTarget
        ? const QiaoyueStatusPill(label: '已授权', tone: QiaoyuePillTone.ready)
        : auth.authorized
        ? const QiaoyueStatusPill(label: '需重新授权', tone: QiaoyuePillTone.warning)
        : const QiaoyueStatusPill(label: '未授权', tone: QiaoyuePillTone.neutral);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '语义检索与向量出站授权'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-semantic-hybrid'),
              icon: QiaoyueIcons.search,
              title: '语义混合检索',
              subtitle: matchesTarget && widget.settings.semanticHybridEnabled
                  ? '本地词元 + 远端向量混合检索'
                  : '未授权或超时时保留本地全文与词元检索',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: widget.settings.semanticHybridEnabled,
                onChanged: memoryActive
                    ? (v) => unawaited(_handleToggleSemantic(v, resolved))
                    : null,
              ),
              onTap: memoryActive
                  ? () => unawaited(
                      _handleToggleSemantic(
                        !widget.settings.semanticHybridEnabled,
                        resolved,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-open-model-routing'),
              icon: QiaoyueIcons.route,
              title: '模型路由',
              subtitle: routingSubtitle,
              onTap: widget.onOpenModelRouting,
            ),
          ],
        ),
        if (resolved.isResolved && profile != null && modelId != null) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('personalization-embedding-auth-card'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    QiaoyueIcon(QiaoyueIcons.approve, size: 17, color: qy.ink),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '远端向量出站授权',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    authStatusPill,
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '接收方：${profile.name} · $modelId\n'
                  '端点：${redactEndpointForDisplay(profile.baseUrl)}（指纹 $endpointFingerprint）',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
                  ),
                ),
                if (matchesTarget) ...[
                  const SizedBox(height: 6),
                  Text(
                    '已授权范围：${[if (auth.allowQueryEmbedding) '查询文本', if (auth.allowNewMemoryEmbedding) '新增记忆', if (auth.allowHistoricalBackfill) '历史回填'].join(' · ')}（${auth.authorizedScopes.map((s) => s.label).join('、')}）',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      color: qy.ink3,
                    ),
                  ),
                ],
                if (protocolSupported && _coverage != null) ...[
                  const SizedBox(height: 8),
                  const QiaoyueDashedDivider(),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '索引覆盖：已索引 ${_coverage!.indexedForActiveModel} / ${_coverage!.totalActive} 条'
                          '${backfillEstimate != null && backfillEstimate.missingCount > 0 ? ' · 待回填 ${backfillEstimate.missingCount} 条（约 ${backfillEstimate.estimatedTokens} token / ${formatUsdCost(backfillEstimate.estimatedCostUsd)}）' : ''}',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (protocolSupported)
                      FilledButton(
                        key: const ValueKey('embedding-auth-configure'),
                        style: AppControlStyle.inkPrimary(
                          context,
                          compact: true,
                        ),
                        onPressed: memoryActive
                            ? () => unawaited(_openAuthSheet(profile, modelId))
                            : null,
                        child: Text(matchesTarget ? '管理授权' : '配置出站授权'),
                      ),
                    if (protocolSupported &&
                        matchesTarget &&
                        auth.allowHistoricalBackfill &&
                        (backfillEstimate?.missingCount ?? 0) > 0)
                      _backfilling
                          ? OutlinedButton.icon(
                              key: const ValueKey('embedding-backfill-cancel'),
                              style: AppControlStyle.secondaryOutlined(
                                context,
                                danger: true,
                                compact: true,
                              ),
                              onPressed: _cancelBackfill,
                              icon: const AppLoadingIndicator.small(),
                              label: const Text('取消回填'),
                            )
                          : OutlinedButton.icon(
                              key: const ValueKey('embedding-backfill-start'),
                              style: AppControlStyle.secondaryOutlined(
                                context,
                                compact: true,
                              ),
                              onPressed: memoryActive ? _startBackfill : null,
                              icon: const QiaoyueIcon(
                                QiaoyueIcons.refresh,
                                size: 14,
                              ),
                              label: Text(
                                '开始回填（${backfillEstimate!.missingCount} 条）',
                              ),
                            ),
                    if (auth.authorized)
                      OutlinedButton(
                        key: const ValueKey('embedding-auth-revoke'),
                        style: AppControlStyle.secondaryOutlined(
                          context,
                          danger: true,
                          compact: true,
                        ),
                        onPressed: _revokeAuth,
                        child: const Text('撤销授权'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _InfoPair extends StatelessWidget {
  const _InfoPair({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 56,
          child: Text(label, style: TextStyle(fontSize: 12.5, color: qy.ink2)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            style: mono
                ? QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 17,
                    color: qy.ink,
                  )
                : TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink,
                  ),
          ),
        ),
      ],
    );
  }
}
