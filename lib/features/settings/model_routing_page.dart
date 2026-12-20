import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_linear_progress_indicator.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/memory_vector_codec.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/model_selection.dart';
import '../../data/models/personalization.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../chat/chat_model_selection.dart';
import '../memory/memory_embedding_service.dart';
import 'model_routing_controller.dart';

/// 按任务用途的模型路由设置页（摘要与标题、子代理、记忆整理、记忆向量及子代理轮次安全阀）。
///
/// 职责边界：
/// - 输入：持久化 [ModelRoutingConfig]、服务商清单、个性化授权与本地记忆覆盖率；
/// - 输出：四个任务槽位的模型配置、向量连通性与维度实测、索引进度展示及授权后补齐入口；
/// - 副作用：写入 [ModelRoutingController]；切换或清空向量模型时递增配置版本并失效缓存；
///   向量测试仅发送固定非个人样例，历史回填严格校验远端出站授权。
class ModelRoutingPage extends ConsumerStatefulWidget {
  const ModelRoutingPage({super.key});

  @override
  ConsumerState<ModelRoutingPage> createState() => _ModelRoutingPageState();
}

class _ModelRoutingPageState extends ConsumerState<ModelRoutingPage> {
  static const _maxTurnPresets = <({int value, String label, String hint})>[
    (value: 0, label: '不限', hint: '默认推荐，与主对话一致，可随时手动停止'),
    (value: 30, label: '30 轮', hint: '轻中度任务安全阀，兼顾成本控制'),
    (value: 60, label: '60 轮', hint: '适合多步代码修改、测试与网页调研'),
    (value: 100, label: '100 轮', hint: '高安全阀，适合超长链路深度排查'),
  ];

  bool _saving = false;
  bool _testingEmbedding = false;
  bool _backfillingEmbedding = false;
  bool _loadingCoverage = false;
  int _coverageLoadSeq = 0;

  MemoryEmbeddingIndexCoverage? _coverage;
  EmbeddingConnectionTestResult? _embeddingTestResult;
  String? _embeddingTestTargetSignature;
  CancelToken? _testCancelToken;
  CancelToken? _backfillCancelToken;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadIndexCoverage);
  }

  @override
  void dispose() {
    _testCancelToken?.cancel('page_disposed');
    _backfillCancelToken?.cancel('page_disposed');
    super.dispose();
  }

  String _embeddingSignature(ModelRoutingConfig routing) {
    final binding = routing.memoryEmbedding;
    if (binding == null) return '';
    return '${binding.profileId}|${binding.modelId}|${routing.memoryEmbeddingOutputDimension ?? ''}';
  }

  Future<void> _loadIndexCoverage() async {
    if (!mounted) return;
    final seq = ++_coverageLoadSeq;
    setState(() => _loadingCoverage = true);
    try {
      final service = await ref.read(memoryEmbeddingServiceProvider.future);
      final coverage = await service.getIndexCoverage();
      if (!mounted || seq != _coverageLoadSeq) return;
      setState(() {
        _coverage = coverage;
        _loadingCoverage = false;
      });
    } on Object {
      if (!mounted || seq != _coverageLoadSeq) return;
      setState(() => _loadingCoverage = false);
    }
  }

  Future<void> _saveRole(ModelRoutingRole role, ModelSelection? next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(modelRoutingControllerProvider.notifier)
          .setRoleModel(role, next);
    } catch (error) {
      if (!mounted) return;
      _showSnack(error is Failure ? error.userMessage : '模型路由保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveMemoryEmbedding({
    required ModelSelection? selection,
    int? outputDimension,
  }) async {
    if (_saving) return;
    _testCancelToken?.cancel('embedding_routing_changed');
    setState(() => _saving = true);
    try {
      await ref
          .read(modelRoutingControllerProvider.notifier)
          .setMemoryEmbedding(
            selection: selection,
            outputDimension: outputDimension,
          );
      if (!mounted) return;
      setState(() {
        _embeddingTestResult = null;
        _embeddingTestTargetSignature = null;
      });
      unawaited(_loadIndexCoverage());
    } catch (error) {
      if (!mounted) return;
      _showSnack(error is Failure ? error.userMessage : '记忆向量配置保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveMaxTurns(int value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(modelRoutingControllerProvider.notifier)
          .setSubagentDefaultMaxTurns(value);
    } catch (error) {
      if (!mounted) return;
      _showSnack(error is Failure ? error.userMessage : '默认轮次上限保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(buildAppSnackBar(content: Text(message)));
  }

  Future<void> _openModelPicker(
    ModelRoutingRole role,
    ModelRoutingConfig routing,
    List<ProviderProfile> profiles,
  ) async {
    final current = routing.bindingFor(role);
    final chosen = await showAppOptionSheet<_ModelPickerChoice>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ModelRolePickerSheet(
        role: role,
        current: current,
        profiles: profiles,
      ),
    );
    if (chosen == null || !mounted) return;
    if (chosen.followMain) {
      await _saveRole(role, null);
      return;
    }
    final profile = chosen.profile!;
    final model = chosen.model!;
    final catalog = ref.read(modelCatalogProvider).value;
    final described = describeChatModelSelection(
      profile: profile,
      model: model.id,
      effort: current?.reasoningEffort ?? ReasoningEffort.off,
      catalog: catalog,
    );
    // 不支持推理的模型思考强度归零；支持推理的模型按目标模型支持范围夹逼，
    // 避免向目录声明不支持关闭思考的模型落入非法 off。
    final clampedEffort = described.supportsReasoning
        ? described.effort
        : ReasoningEffort.off;
    await _saveRole(
      role,
      ModelSelection(
        profileId: profile.id,
        modelId: model.id,
        reasoningEffort: clampedEffort,
      ),
    );
  }

  Future<void> _openEmbeddingConfigSheet(
    ModelRoutingConfig routing,
    List<ProviderProfile> profiles,
  ) async {
    final result = await showAppOptionSheet<_EmbeddingConfigResult>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _MemoryEmbeddingConfigSheet(
        current: routing.memoryEmbedding,
        currentDimension: routing.memoryEmbeddingOutputDimension,
        profiles: profiles,
      ),
    );
    if (result == null || !mounted) return;
    if (result.cleared) {
      await _saveMemoryEmbedding(selection: null, outputDimension: null);
      return;
    }
    await _saveMemoryEmbedding(
      selection: ModelSelection(
        profileId: result.profileId!,
        modelId: result.modelId!,
      ),
      outputDimension: result.outputDimension,
    );
  }

  Future<void> _runEmbeddingConnectionTest(
    ModelRoutingConfig routing,
    ChatModelSelection selection,
  ) async {
    if (_testingEmbedding) return;
    final signature = _embeddingSignature(routing);
    final cancelToken = CancelToken();
    _testCancelToken?.cancel('superseded');
    _testCancelToken = cancelToken;
    setState(() {
      _testingEmbedding = true;
      _embeddingTestResult = null;
      _embeddingTestTargetSignature = signature;
    });
    try {
      final service = await ref.read(memoryEmbeddingServiceProvider.future);
      final result = await service.testConnection(
        profile: selection.profile,
        modelId: selection.model,
        outputDimension: routing.memoryEmbeddingOutputDimension,
        cancelToken: cancelToken,
      );
      if (!mounted || cancelToken.isCancelled) return;
      setState(() {
        _embeddingTestResult = result;
        _embeddingTestTargetSignature = signature;
      });
    } catch (error) {
      if (!mounted || cancelToken.isCancelled) return;
      setState(() {
        _embeddingTestResult = EmbeddingConnectionTestResult(
          ok: false,
          latencyMs: 0,
          errorMessage: error is Failure ? error.userMessage : '向量连接测试失败',
          fallbackReason: MemoryVectorFallbackReason.requestFailed,
        );
        _embeddingTestTargetSignature = signature;
      });
    } finally {
      if (identical(_testCancelToken, cancelToken)) {
        _testCancelToken = null;
      }
      if (mounted) setState(() => _testingEmbedding = false);
    }
  }

  bool _hasBackfillAuthorization({
    required GlobalPersonalizationSettings personalization,
    required ProviderProfile profile,
    required String modelId,
  }) {
    final endpointFingerprint = computeEndpointFingerprint(profile.baseUrl);
    final auth = personalization.embeddingAuthorization;
    return MemoryScopeType.values.any(
      (scope) => auth.allowsBackfill(
        profileId: profile.id,
        endpointFingerprint: endpointFingerprint,
        modelId: modelId,
        scope: scope,
      ),
    );
  }

  Future<void> _handleBackfillPressed({
    required ChatModelSelection selection,
    required GlobalPersonalizationSettings personalization,
    required List<MemoryEntry> allMemories,
  }) async {
    if (_backfillingEmbedding || _saving) return;
    if (!personalization.personalizationEnabled ||
        !personalization.memoryEnabled) {
      _showSnack('先在「个性化与记忆」中开启个性化与长期记忆');
      return;
    }

    final hasAuth = _hasBackfillAuthorization(
      personalization: personalization,
      profile: selection.profile,
      modelId: selection.model,
    );
    if (!hasAuth) {
      final authorized = await _openEmbeddingAuthSheet(
        profile: selection.profile,
        modelId: selection.model,
        personalization: personalization,
        allMemories: allMemories,
      );
      if (!authorized || !mounted) return;
    }
    await _executeBackfill();
  }

  Future<bool> _openEmbeddingAuthSheet({
    required ProviderProfile profile,
    required String modelId,
    required GlobalPersonalizationSettings personalization,
    required List<MemoryEntry> allMemories,
  }) async {
    final decision = await showAppOptionSheet<_EmbeddingAuthDecision>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _EmbeddingBackfillAuthSheet(
        profile: profile,
        modelId: modelId,
        personalization: personalization,
        coverage: _coverage,
        allMemories: allMemories,
      ),
    );
    if (decision == null || !mounted) return false;
    if (decision.openPersonalization) {
      unawaited(context.push('/settings/personalization'));
      return false;
    }
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final endpointFingerprint = computeEndpointFingerprint(profile.baseUrl);
      await repo.update((current) {
        final prev = current.embeddingAuthorization;
        return current.copyWith(
          embeddingAuthorization: prev.copyWith(
            authorized: true,
            profileId: profile.id,
            endpointFingerprint: endpointFingerprint,
            modelId: modelId,
            allowQueryEmbedding: decision.allowQuery,
            allowNewMemoryEmbedding: decision.allowNewMemory,
            allowHistoricalBackfill: decision.allowBackfill,
            authorizedScopes: decision.scopes,
            authorizedAt: DateTime.now(),
            configVersion: prev.configVersion + 1,
          ),
        );
      });
      return true;
    } catch (error) {
      if (!mounted) return false;
      _showSnack(error is Failure ? error.userMessage : '保存向量授权失败');
      return false;
    }
  }

  Future<void> _executeBackfill() async {
    if (_backfillingEmbedding) return;
    final cancelToken = CancelToken();
    _backfillCancelToken?.cancel('superseded');
    _backfillCancelToken = cancelToken;
    setState(() => _backfillingEmbedding = true);
    try {
      final service = await ref.read(memoryEmbeddingServiceProvider.future);
      final result = await service.backfillMissingEmbeddings(
        cancelToken: cancelToken,
      );
      if (!mounted) return;
      unawaited(_loadIndexCoverage());
      _showSnack(_formatBackfillSummary(result));
    } catch (error) {
      if (!mounted) return;
      _showSnack(error is Failure ? error.userMessage : '向量索引回填失败');
    } finally {
      if (identical(_backfillCancelToken, cancelToken)) {
        _backfillCancelToken = null;
      }
      if (mounted) setState(() => _backfillingEmbedding = false);
    }
  }

  void _cancelBackfill() {
    _backfillCancelToken?.cancel('user_cancelled');
  }

  String _formatBackfillSummary(EmbeddingBackfillResult res) {
    if (res.cancelled) {
      return res.updated > 0 ? '已取消索引回填，已完成 ${res.updated} 条' : '已取消索引回填';
    }
    if (res.stoppedByBudget) {
      return res.updated > 0
          ? '已达到每日向量预算上限，本次已索引 ${res.updated} 条'
          : '已达到每日向量预算上限';
    }
    if (res.fallbackReason == MemoryVectorFallbackReason.unauthorized) {
      return res.message ?? '当前向量模型尚未获得历史记忆回填授权';
    }
    if (res.failed > 0) {
      return res.updated > 0
          ? '已索引 ${res.updated} 条，${res.failed} 条失败'
          : '向量索引回填失败（${res.failed} 条）';
    }
    if (res.updated > 0) {
      return '已补齐 ${res.updated} 条记忆向量索引';
    }
    return res.message ?? '所有已授权活跃记忆已完成向量索引';
  }

  Future<void> _openEffortPicker(
    ModelRoutingRole role,
    ModelSelection binding,
    ChatModelSelection selection,
  ) async {
    final supportedEfforts = selection.supportedReasoningEfforts;
    if (supportedEfforts.isEmpty) return;
    final chosen = await showAppOptionSheet<ReasoningEffort>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ReasoningEffortSheet(
        title: '${role.label}思考强度',
        current: selection.effort,
        supportedEfforts: supportedEfforts,
      ),
    );
    if (chosen == null || !mounted) return;
    await _saveRole(role, binding.copyWith(reasoningEffort: chosen));
  }

  Future<void> _openMaxTurnsPicker(int current) async {
    final chosen = await showAppOptionSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final qy = sheetContext.qy;
        return AppSheet(
          title: '子代理轮次安全阀',
          subtitle: '默认不限（与主对话一致），可按需设置高安全阀；仍受父任务剩余预算约束',
          scrollableChild: false,
          fitContent: true,
          child: QiaoyueGroupedCard(
            children: [
              for (final preset in _maxTurnPresets)
                QiaoyueSettingsRow(
                  key: ValueKey('subagent-max-turns-${preset.value}'),
                  icon: QiaoyueIcons.repeat,
                  title: preset.label,
                  subtitle: preset.hint,
                  showChevron: false,
                  trailing: current == preset.value
                      ? QiaoyueIcon(
                          QiaoyueIcons.confirm,
                          size: 18,
                          color: qy.accent,
                        )
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(preset.value),
                ),
            ],
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    await _saveMaxTurns(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    ref.listen<ModelRoutingConfig>(modelRoutingControllerProvider, (
      prev,
      next,
    ) {
      if (prev?.embeddingConfigVersion != next.embeddingConfigVersion) {
        unawaited(_loadIndexCoverage());
      }
    });
    ref.listen<AsyncValue<List<MemoryEntry>>>(memoriesProvider, (prev, next) {
      if (prev?.value?.length != next.value?.length) {
        unawaited(_loadIndexCoverage());
      }
    });

    final routing = ref.watch(modelRoutingControllerProvider);
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];
    final catalog = ref.watch(modelCatalogProvider).value;
    final personalization =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final allMemories = ref.watch(memoriesProvider).value ?? const [];

    final summaryResolved = resolveModelRole(
      role: ModelRoutingRole.summaryAndTitle,
      routing: routing,
      profiles: profiles,
      catalog: catalog,
    );
    final subagentResolved = resolveModelRole(
      role: ModelRoutingRole.subagent,
      routing: routing,
      profiles: profiles,
      catalog: catalog,
    );
    final consolidationResolved = resolveModelRole(
      role: ModelRoutingRole.memoryConsolidation,
      routing: routing,
      profiles: profiles,
      catalog: catalog,
    );
    final embeddingResolved = resolveModelRole(
      role: ModelRoutingRole.memoryEmbedding,
      routing: routing,
      profiles: profiles,
      catalog: catalog,
    );

    final currentEmbeddingSignature = _embeddingSignature(routing);
    final activeTestResult =
        _embeddingTestTargetSignature == currentEmbeddingSignature
        ? _embeddingTestResult
        : null;
    final embeddingSelection = embeddingResolved.selection;
    final hasBackfillAuth =
        embeddingResolved.isResolved &&
        embeddingSelection != null &&
        _isEmbeddingProtocolSupported(embeddingSelection.profile.protocol) &&
        _hasBackfillAuthorization(
          personalization: personalization,
          profile: embeddingSelection.profile,
          modelId: embeddingSelection.model,
        );

    return AppScaffold(
      title: '模型路由',
      body: settingsListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const QiaoyueSectionHeader(title: '摘要与标题'),
          const SizedBox(height: 8),
          _RoleRoutingCard(
            role: ModelRoutingRole.summaryAndTitle,
            icon: QiaoyueIcons.summarize,
            resolved: summaryResolved,
            saving: _saving,
            onPickModel: () => unawaited(
              _openModelPicker(
                ModelRoutingRole.summaryAndTitle,
                routing,
                profiles,
              ),
            ),
            onPickEffort: (binding, selection) => unawaited(
              _openEffortPicker(
                ModelRoutingRole.summaryAndTitle,
                binding,
                selection,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '用于上下文压缩与首轮自动标题。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '子代理'),
          const SizedBox(height: 8),
          _RoleRoutingCard(
            role: ModelRoutingRole.subagent,
            icon: QiaoyueIcons.subagent,
            resolved: subagentResolved,
            saving: _saving,
            showToolCapabilityWarning: true,
            onPickModel: () => unawaited(
              _openModelPicker(ModelRoutingRole.subagent, routing, profiles),
            ),
            onPickEffort: (binding, selection) => unawaited(
              _openEffortPicker(ModelRoutingRole.subagent, binding, selection),
            ),
            extraRows: [
              QiaoyueSettingsRow(
                key: const ValueKey('routing-subagent-max-turns'),
                icon: QiaoyueIcons.repeat,
                title: '轮次安全阀',
                trailingText: routing.subagentDefaultMaxTurns == 0
                    ? '不限'
                    : '${routing.subagentDefaultMaxTurns} 轮',
                onTap: _saving
                    ? null
                    : () => unawaited(
                        _openMaxTurnsPicker(routing.subagentDefaultMaxTurns),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '委派子任务默认使用此模型，失效时不静默切换。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '记忆整理'),
          const SizedBox(height: 8),
          _RoleRoutingCard(
            role: ModelRoutingRole.memoryConsolidation,
            icon: QiaoyueIcons.memory,
            resolved: consolidationResolved,
            saving: _saving,
            onPickModel: () => unawaited(
              _openModelPicker(
                ModelRoutingRole.memoryConsolidation,
                routing,
                profiles,
              ),
            ),
            onPickEffort: (binding, selection) => unawaited(
              _openEffortPicker(
                ModelRoutingRole.memoryConsolidation,
                binding,
                selection,
              ),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '记忆向量'),
          const SizedBox(height: 8),
          _MemoryEmbeddingRoutingCard(
            routing: routing,
            resolved: embeddingResolved,
            coverage: _coverage,
            loadingCoverage: _loadingCoverage,
            hasBackfillAuth: hasBackfillAuth,
            saving: _saving,
            testing: _testingEmbedding,
            backfilling: _backfillingEmbedding,
            testResult: activeTestResult,
            onConfigure: () =>
                unawaited(_openEmbeddingConfigSheet(routing, profiles)),
            onTestConnection: embeddingSelection == null
                ? null
                : () => unawaited(
                    _runEmbeddingConnectionTest(routing, embeddingSelection),
                  ),
            onBackfill: embeddingSelection == null
                ? null
                : () => unawaited(
                    _handleBackfillPressed(
                      selection: embeddingSelection,
                      personalization: personalization,
                      allMemories: allMemories,
                    ),
                  ),
            onCancelBackfill: _cancelBackfill,
          ),
        ],
      ),
    );
  }
}

class _RoleRoutingCard extends StatelessWidget {
  const _RoleRoutingCard({
    required this.role,
    required this.icon,
    required this.resolved,
    required this.saving,
    required this.onPickModel,
    required this.onPickEffort,
    this.showToolCapabilityWarning = false,
    this.extraRows = const [],
  });

  final ModelRoutingRole role;
  final QiaoyueIconData icon;
  final ResolvedModelRole resolved;
  final bool saving;
  final VoidCallback onPickModel;
  final void Function(ModelSelection binding, ChatModelSelection selection)
  onPickEffort;
  final bool showToolCapabilityWarning;
  final List<Widget> extraRows;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selection = resolved.selection;
    final binding = resolved.configuredBinding;
    final matchedModel = selection?.profile.models
        .where((m) => m.id == selection.model)
        .firstOrNull;
    final modelDisplayName = matchedModel?.label ?? selection?.model ?? '';

    final String? subtitle;
    final QiaoyueStatusPill pill;
    switch (resolved.status) {
      case ModelRoleResolutionStatus.followingMain:
        subtitle = null;
        pill = const QiaoyueStatusPill(
          label: '跟随主模型',
          tone: QiaoyuePillTone.neutral,
          showDot: false,
        );
      case ModelRoleResolutionStatus.resolved:
        subtitle = '${selection!.profile.name} · $modelDisplayName';
        pill = const QiaoyueStatusPill(
          label: '已指定',
          tone: QiaoyuePillTone.ready,
          showDot: false,
        );
      case ModelRoleResolutionStatus.unavailable:
        subtitle = resolved.unavailableReason ?? '所选模型不可用，请重新选择';
        pill = const QiaoyueStatusPill(
          label: '已失效',
          tone: QiaoyuePillTone.warning,
        );
    }

    final showReasoningRow =
        resolved.isResolved &&
        selection != null &&
        selection.supportsReasoning &&
        selection.supportedReasoningEfforts.isNotEmpty &&
        binding != null;

    final showToolsWarning =
        showToolCapabilityWarning &&
        resolved.isResolved &&
        selection != null &&
        !selection.supportsTools;

    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          key: ValueKey('routing-role-${role.name}'),
          icon: icon,
          title: '执行模型',
          subtitle: subtitle,
          trailing: pill,
          onTap: saving ? null : onPickModel,
        ),
        if (resolved.isResolved && selection != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _CapabilityChip(
                      label: selection.supportsTools ? '支持工具' : '不支持工具',
                      active: selection.supportsTools,
                      warning: showToolsWarning,
                    ),
                    _CapabilityChip(
                      label: selection.supportsImages ? '支持视觉' : '纯文本',
                      active: selection.supportsImages,
                    ),
                    if (selection.supportsAudio)
                      const _CapabilityChip(label: '支持音频', active: true),
                    if (selection.supportsVideo)
                      const _CapabilityChip(label: '支持视频', active: true),
                    _CapabilityChip(
                      label: selection.supportsReasoning ? '支持思考' : '常规输出',
                      active: selection.supportsReasoning,
                    ),
                  ],
                ),
                if (showToolsWarning) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: ValueKey('routing-no-tools-warning-${role.name}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: qy.errBg,
                      borderRadius: AppRadius.innerAll,
                      border: Border.all(color: qy.err.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: QiaoyueIcon(
                            QiaoyueIcons.warning,
                            size: 14,
                            color: qy.err,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '当前模型未启用工具能力，委派需要调用工具的子任务时将无法正常执行。',
                            style: TextStyle(
                              fontSize: 12,
                              height: 17 / 12,
                              color: qy.err,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (resolved.isUnavailable)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Container(
              key: ValueKey('routing-unavailable-${role.name}'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.err.withValues(alpha: 0.25)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: QiaoyueIcon(
                      QiaoyueIcons.error,
                      size: 14,
                      color: qy.err,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${resolved.unavailableReason ?? '原模型配置已失效'}。点按上方条目重新选择，或恢复「跟随主对话模型」。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.err,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (showReasoningRow)
          QiaoyueSettingsRow(
            key: ValueKey('routing-effort-${role.name}'),
            icon: QiaoyueIcons.reasoning,
            title: '思考强度',
            subtitle: '按目标模型能力单独配置',
            trailingText: selection.effort.label,
            showChevron: selection.supportedReasoningEfforts.length > 1,
            onTap: saving || selection.supportedReasoningEfforts.length <= 1
                ? null
                : () => onPickEffort(binding, selection),
          ),
        ...extraRows,
      ],
    );
  }
}

class _MemoryEmbeddingRoutingCard extends StatelessWidget {
  const _MemoryEmbeddingRoutingCard({
    required this.routing,
    required this.resolved,
    required this.coverage,
    required this.loadingCoverage,
    required this.hasBackfillAuth,
    required this.saving,
    required this.testing,
    required this.backfilling,
    required this.testResult,
    required this.onConfigure,
    required this.onTestConnection,
    required this.onBackfill,
    required this.onCancelBackfill,
  });

  final ModelRoutingConfig routing;
  final ResolvedModelRole resolved;
  final MemoryEmbeddingIndexCoverage? coverage;
  final bool loadingCoverage;
  final bool hasBackfillAuth;
  final bool saving;
  final bool testing;
  final bool backfilling;
  final EmbeddingConnectionTestResult? testResult;
  final VoidCallback onConfigure;
  final VoidCallback? onTestConnection;
  final VoidCallback? onBackfill;
  final VoidCallback onCancelBackfill;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selection = resolved.selection;
    final unsupportedProtocol =
        resolved.isResolved &&
        selection != null &&
        !_isEmbeddingProtocolSupported(selection.profile.protocol);
    final usable =
        resolved.isResolved && selection != null && !unsupportedProtocol;

    final dimTag = routing.memoryEmbeddingOutputDimension == null
        ? ''
        : ' · ${routing.memoryEmbeddingOutputDimension} 维';

    final String? subtitle;
    final QiaoyueStatusPill pill;
    if (resolved.isUnavailable) {
      subtitle = resolved.unavailableReason ?? '所选服务商或模型不可用';
      pill = const QiaoyueStatusPill(
        label: '已失效',
        tone: QiaoyuePillTone.warning,
      );
    } else if (unsupportedProtocol) {
      subtitle = '${selection.profile.name} · 不支持向量接口';
      pill = const QiaoyueStatusPill(
        label: '不支持',
        tone: QiaoyuePillTone.warning,
      );
    } else if (usable) {
      subtitle = '${selection.profile.name} · ${selection.model}$dimTag';
      pill = const QiaoyueStatusPill(
        label: '已绑定',
        tone: QiaoyuePillTone.ready,
        showDot: false,
      );
    } else {
      subtitle = null;
      pill = const QiaoyueStatusPill(
        label: '未绑定',
        tone: QiaoyuePillTone.neutral,
        showDot: false,
      );
    }

    final displayDim =
        coverage?.activeDim ??
        routing.memoryEmbeddingOutputDimension ??
        (testResult?.ok == true ? testResult!.dimension : null);
    final totalActive = coverage?.totalActive ?? 0;
    final indexed = coverage?.indexedForActiveModel ?? 0;
    final missing = coverage?.missingCount ?? 0;
    final ratio = totalActive <= 0
        ? 1.0
        : (indexed / totalActive).clamp(0.0, 1.0);

    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          key: const ValueKey('routing-role-memoryEmbedding'),
          icon: QiaoyueIcons.database,
          title: '向量模型',
          subtitle: subtitle,
          trailing: pill,
          onTap: saving || backfilling ? null : onConfigure,
        ),
        if (resolved.isUnavailable || unsupportedProtocol)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Container(
              key: const ValueKey('routing-unavailable-memoryEmbedding'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.err.withValues(alpha: 0.25)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: QiaoyueIcon(
                      QiaoyueIcons.error,
                      size: 14,
                      color: qy.err,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      unsupportedProtocol
                          ? '当前协议（${_protocolLabel(selection.profile.protocol)}）不支持向量接口，改选 OpenAI 兼容或 Google 服务商，或清空绑定。'
                          : '${resolved.unavailableReason ?? '向量模型配置已失效'}。点按上方条目重新配置或清空绑定。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.err,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (usable)
          Padding(
            key: const ValueKey('routing-embedding-coverage'),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        loadingCoverage && coverage == null
                            ? '正在读取索引进度…'
                            : '已索引 $indexed / $totalActive 条',
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ),
                    if (displayDim != null) ...[
                      const SizedBox(width: 8),
                      QiaoyueStatusPill(
                        label: '$displayDim 维',
                        tone: QiaoyuePillTone.neutral,
                        showDot: false,
                      ),
                    ],
                    if (!hasBackfillAuth) ...[
                      const SizedBox(width: 6),
                      const QiaoyueStatusPill(
                        label: '未授权回填',
                        tone: QiaoyuePillTone.warning,
                        showDot: false,
                      ),
                    ],
                  ],
                ),
                if (coverage != null && totalActive > 0) ...[
                  const SizedBox(height: 8),
                  AppLinearProgressIndicator(
                    value: backfilling ? null : ratio,
                    height: 4,
                    color: qy.accent,
                    semanticsLabel: '记忆向量索引覆盖进度',
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('routing-embedding-test'),
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ),
                      onPressed: saving || testing || backfilling
                          ? null
                          : onTestConnection,
                      icon: testing
                          ? const AppLoadingIndicator.small(
                              semanticsLabel: '正在测试向量连接',
                            )
                          : const QiaoyueIcon(
                              QiaoyueIcons.testConnection,
                              size: 15,
                            ),
                      label: Text(testing ? '测试中…' : '测试连接与维度'),
                    ),
                    if (backfilling) ...[
                      OutlinedButton.icon(
                        key: const ValueKey(
                          'routing-embedding-backfill-cancel',
                        ),
                        style: AppControlStyle.secondaryOutlined(
                          context,
                          compact: true,
                          danger: true,
                        ),
                        onPressed: onCancelBackfill,
                        icon: const QiaoyueIcon(QiaoyueIcons.close, size: 15),
                        label: const Text('取消回填'),
                      ),
                    ] else
                      FilledButton.icon(
                        key: const ValueKey('routing-embedding-backfill'),
                        style: AppControlStyle.inkPrimary(
                          context,
                          compact: true,
                        ),
                        onPressed:
                            saving ||
                                testing ||
                                (coverage != null && totalActive == 0)
                            ? null
                            : onBackfill,
                        icon: const QiaoyueIcon(QiaoyueIcons.refresh, size: 15),
                        label: Text(missing > 0 ? '一键补齐索引' : '重建索引'),
                      ),
                  ],
                ),
                if (testResult != null) ...[
                  const SizedBox(height: 10),
                  _EmbeddingTestResultBanner(result: testResult!),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _EmbeddingTestResultBanner extends StatelessWidget {
  const _EmbeddingTestResultBanner({required this.result});

  final EmbeddingConnectionTestResult result;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final ok = result.ok;
    final bg = ok ? qy.readyBg : qy.errBg;
    final fg = ok ? qy.ready : qy.err;
    final borderColor = ok ? qy.ready.withValues(alpha: 0.25) : qy.errBorder;

    final message = ok
        ? '连接正常 · ${result.dimension ?? '-'} 维 · ${result.latencyMs} ms'
        : (result.errorMessage ?? '向量连接测试失败');

    return Container(
      key: const ValueKey('routing-embedding-test-result'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: QiaoyueIcon(
              ok ? QiaoyueIcons.success : QiaoyueIcons.error,
              size: 14,
              color: fg,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                height: 17 / 12,
                color: fg,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmbeddingConfigResult {
  const _EmbeddingConfigResult.cleared()
    : cleared = true,
      profileId = null,
      modelId = null,
      outputDimension = null;

  const _EmbeddingConfigResult.saved({
    required String this.profileId,
    required String this.modelId,
    this.outputDimension,
  }) : cleared = false;

  final bool cleared;
  final String? profileId;
  final String? modelId;
  final int? outputDimension;
}

class _MemoryEmbeddingConfigSheet extends StatefulWidget {
  const _MemoryEmbeddingConfigSheet({
    required this.current,
    required this.currentDimension,
    required this.profiles,
  });

  final ModelSelection? current;
  final int? currentDimension;
  final List<ProviderProfile> profiles;

  @override
  State<_MemoryEmbeddingConfigSheet> createState() =>
      _MemoryEmbeddingConfigSheetState();
}

class _MemoryEmbeddingConfigSheetState
    extends State<_MemoryEmbeddingConfigSheet> {
  static const _openAiSuggestions = <String>[
    'text-embedding-3-small',
    'text-embedding-3-large',
    'bge-m3',
  ];
  static const _googleSuggestions = <String>[
    'text-embedding-004',
    'gemini-embedding-001',
  ];

  late final TextEditingController _modelController;
  late final TextEditingController _dimController;
  String? _selectedProfileId;
  String? _modelError;
  String? _dimError;

  @override
  void initState() {
    super.initState();
    final supportedProfiles = widget.profiles
        .where((p) => _isEmbeddingProtocolSupported(p.protocol))
        .toList();
    final currentProfileId = widget.current?.profileId;
    if (currentProfileId != null &&
        supportedProfiles.any((p) => p.id == currentProfileId)) {
      _selectedProfileId = currentProfileId;
    } else if (supportedProfiles.isNotEmpty) {
      _selectedProfileId = supportedProfiles.first.id;
    }
    _modelController = TextEditingController(
      text: widget.current?.modelId ?? '',
    );
    _dimController = TextEditingController(
      text: widget.currentDimension?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _modelController.dispose();
    _dimController.dispose();
    super.dispose();
  }

  ProviderProfile? get _selectedProfile =>
      widget.profiles.where((p) => p.id == _selectedProfileId).firstOrNull;

  List<String> _suggestionsFor(ProviderProfile? profile) {
    if (profile == null) return _openAiSuggestions;
    final fromProfile = <String>[
      for (final m in profile.models)
        if (m.enabled && _looksLikeEmbeddingModel(m.id)) m.id,
    ];
    final defaults = profile.protocol == ApiProtocol.googleGenerativeAi
        ? _googleSuggestions
        : _openAiSuggestions;
    return {...fromProfile, ...defaults}.toList();
  }

  static bool _looksLikeEmbeddingModel(String id) {
    final lower = id.toLowerCase();
    return lower.contains('embed') ||
        lower.contains('bge-') ||
        lower.contains('e5-') ||
        lower.contains('gte-') ||
        lower.contains('m3e') ||
        lower.contains('nomic-embed') ||
        lower.contains('jina-embeddings');
  }

  void _submit() {
    final profile = _selectedProfile;
    if (profile == null || !_isEmbeddingProtocolSupported(profile.protocol)) {
      return;
    }
    final modelId = _modelController.text.trim();
    final rawDim = _dimController.text.trim();
    String? modelErr;
    String? dimErr;
    int? parsedDim;
    if (modelId.isEmpty) {
      modelErr = '输入向量模型 ID';
    }
    if (rawDim.isNotEmpty) {
      final v = int.tryParse(rawDim);
      if (v == null || v <= 0 || v > 16384) {
        dimErr = '维度需为 1–16384 的正整数';
      } else {
        parsedDim = v;
      }
    }
    if (modelErr != null || dimErr != null) {
      setState(() {
        _modelError = modelErr;
        _dimError = dimErr;
      });
      return;
    }
    Navigator.of(context).pop(
      _EmbeddingConfigResult.saved(
        profileId: profile.id,
        modelId: modelId,
        outputDimension: parsedDim,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selected = _selectedProfile;
    final hasSupportedProvider = widget.profiles.any(
      (p) => _isEmbeddingProtocolSupported(p.protocol),
    );
    final suggestions = _suggestionsFor(selected);
    final hintModel = selected?.protocol == ApiProtocol.googleGenerativeAi
        ? 'text-embedding-004'
        : 'text-embedding-3-small / bge-m3';

    return AppSheet(
      title: '配置记忆向量模型',
      scrollableChild: false,
      fitContent: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const QiaoyueSectionHeader(title: '服务商'),
          const SizedBox(height: 8),
          if (widget.profiles.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Text(
                '尚未添加服务商，先在「服务商与模型」中添加 OpenAI 兼容或 Google 服务商。',
                style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
              ),
            )
          else
            QiaoyueGroupedCard(
              children: [
                for (final profile in widget.profiles)
                  _EmbeddingProviderRow(
                    profile: profile,
                    supported: _isEmbeddingProtocolSupported(profile.protocol),
                    selected: _selectedProfileId == profile.id,
                    onTap: _isEmbeddingProtocolSupported(profile.protocol)
                        ? () => setState(() {
                            _selectedProfileId = profile.id;
                          })
                        : null,
                  ),
              ],
            ),
          if (widget.profiles.isNotEmpty && !hasSupportedProvider) ...[
            const SizedBox(height: 10),
            const QiaoyueFieldError(
              '当前已配置服务商均不支持向量接口，需添加 OpenAI 兼容或 Google 服务商。',
            ),
          ],
          const SizedBox(height: 16),
          const QiaoyueFieldLabel('模型 ID', requiredField: true),
          TextField(
            key: const ValueKey('embedding-model-id-field'),
            controller: _modelController,
            enabled: hasSupportedProvider,
            textInputAction: TextInputAction.next,
            style: QiaoyueTypography.mono(
              fontSize: 13,
              height: 20,
              color: qy.ink,
            ),
            onChanged: (_) {
              if (_modelError != null) setState(() => _modelError = null);
            },
            decoration: InputDecoration(
              hintText: hintModel,
              hintStyle: QiaoyueTypography.mono(
                fontSize: 13,
                height: 20,
                color: qy.ink2,
              ),
            ),
          ),
          if (_modelError != null) QiaoyueFieldError(_modelError!),
          if (hasSupportedProvider && suggestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final id in suggestions)
                  Material(
                    color: _modelController.text.trim() == id
                        ? qy.sel
                        : qy.track,
                    borderRadius: AppRadius.tagAll,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: ValueKey('embedding-preset-$id'),
                      onTap: () => setState(() {
                        _modelController.text = id;
                        _modelError = null;
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Text(
                          id,
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 16,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          const QiaoyueFieldLabel('输出维度（可选）'),
          TextField(
            key: const ValueKey('embedding-dimension-field'),
            controller: _dimController,
            enabled: hasSupportedProvider,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: QiaoyueTypography.mono(
              fontSize: 13,
              height: 20,
              color: qy.ink,
            ),
            onChanged: (_) {
              if (_dimError != null) setState(() => _dimError = null);
            },
            decoration: InputDecoration(
              hintText: '留空使用模型默认维度，如 1536、768',
              hintStyle: TextStyle(fontSize: 13, color: qy.ink2),
            ),
          ),
          if (_dimError != null) QiaoyueFieldError(_dimError!),
          const SizedBox(height: 18),
          Row(
            children: [
              if (widget.current != null) ...[
                OutlinedButton(
                  key: const ValueKey('embedding-clear-button'),
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    danger: true,
                  ),
                  onPressed: () =>
                      Navigator.of(context)
                          .pop(const _EmbeddingConfigResult.cleared()),
                  child: const Text('清空绑定'),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: FilledButton(
                  key: const ValueKey('embedding-save-button'),
                  style: AppControlStyle.inkPrimary(context),
                  onPressed: hasSupportedProvider ? _submit : null,
                  child: const Text('保存'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmbeddingProviderRow extends StatelessWidget {
  const _EmbeddingProviderRow({
    required this.profile,
    required this.supported,
    required this.selected,
    required this.onTap,
  });

  final ProviderProfile profile;
  final bool supported;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: supported ? qy.user : qy.track,
                  borderRadius: AppRadius.innerAll,
                ),
                alignment: Alignment.center,
                child: QiaoyueIcon(
                  QiaoyueIcons.cloud,
                  size: 17,
                  color: supported ? qy.ink : qy.ink2,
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
                      fontSize: 14.5,
                      height: 20 / 14.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: supported ? qy.ink : qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _protocolLabel(profile.protocol),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (!supported)
              const QiaoyueStatusPill(
                label: '不支持向量接口',
                tone: QiaoyuePillTone.warning,
                showDot: false,
              )
            else if (selected)
              QiaoyueIcon(QiaoyueIcons.confirm, size: 18, color: qy.accent),
          ],
        ),
      ),
    );
    if (!supported || onTap == null) {
      return Semantics(
        key: ValueKey('embedding-provider-${profile.id}'),
        enabled: false,
        child: content,
      );
    }
    return InkWell(
      key: ValueKey('embedding-provider-${profile.id}'),
      onTap: onTap,
      child: content,
    );
  }
}

class _EmbeddingAuthDecision {
  const _EmbeddingAuthDecision.openPersonalization()
    : openPersonalization = true,
      allowQuery = false,
      allowNewMemory = false,
      allowBackfill = false,
      scopes = const {};

  const _EmbeddingAuthDecision.grant({
    required this.allowQuery,
    required this.allowNewMemory,
    required this.allowBackfill,
    required this.scopes,
  }) : openPersonalization = false;

  final bool openPersonalization;
  final bool allowQuery;
  final bool allowNewMemory;
  final bool allowBackfill;
  final Set<MemoryScopeType> scopes;
}

class _EmbeddingBackfillAuthSheet extends StatefulWidget {
  const _EmbeddingBackfillAuthSheet({
    required this.profile,
    required this.modelId,
    required this.personalization,
    required this.coverage,
    required this.allMemories,
  });

  final ProviderProfile profile;
  final String modelId;
  final GlobalPersonalizationSettings personalization;
  final MemoryEmbeddingIndexCoverage? coverage;
  final List<MemoryEntry> allMemories;

  @override
  State<_EmbeddingBackfillAuthSheet> createState() =>
      _EmbeddingBackfillAuthSheetState();
}

class _EmbeddingBackfillAuthSheetState
    extends State<_EmbeddingBackfillAuthSheet> {
  late bool _allowQuery;
  late bool _allowNewMemory;
  late bool _allowBackfill;
  late Set<MemoryScopeType> _scopes;

  @override
  void initState() {
    super.initState();
    final prev = widget.personalization.embeddingAuthorization;
    final endpointFingerprint = computeEndpointFingerprint(
      widget.profile.baseUrl,
    );
    final sameTarget = prev.matchesTarget(
      profileId: widget.profile.id,
      endpointFingerprint: endpointFingerprint,
      modelId: widget.modelId,
    );
    _allowQuery = sameTarget ? prev.allowQueryEmbedding : true;
    _allowNewMemory = sameTarget ? prev.allowNewMemoryEmbedding : true;
    _allowBackfill = sameTarget ? prev.allowHistoricalBackfill : true;
    if (sameTarget && prev.authorizedScopes.isNotEmpty) {
      _scopes = {...prev.authorizedScopes};
    } else {
      final readScope = widget.personalization.memoryReadScope;
      _scopes = {
        if (readScope.allowsGlobal) MemoryScopeType.global,
        if (readScope.allowsAssistant) MemoryScopeType.assistant,
        if (readScope.allowsProject) MemoryScopeType.project,
      };
      if (_scopes.isEmpty) {
        _scopes = {MemoryScopeType.global};
      }
    }
  }

  ({int count, double estUsd}) _estimateForSelectedScopes() {
    final now = DateTime.now();
    var count = 0;
    var estTokens = 0;
    final activeKey = widget.coverage?.activeModelKey;
    final activeDim = widget.coverage?.activeDim;
    for (final entry in widget.allMemories) {
      if (!entry.enabled || entry.isExpiredAt(now)) continue;
      if (!_scopes.contains(entry.scopeType)) continue;
      if (activeKey != null &&
          activeDim != null &&
          activeDim > 0 &&
          entry.hasValidEmbeddingFor(modelKey: activeKey, dim: activeDim)) {
        continue;
      }
      count++;
      final chars = entry.content.trim().length + entry.topic.trim().length;
      estTokens += chars <= 0 ? 1 : (chars * 0.85).ceil();
    }
    return (count: count, estUsd: (estTokens * 0.15) / 1000000.0);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final est = _estimateForSelectedScopes();
    final costLabel = est.count == 0
        ? '\$0'
        : est.estUsd < 0.001
        ? '< \$0.001'
        : '约 \$${est.estUsd.toStringAsFixed(3)}';
    final canConfirm = _allowBackfill && _scopes.isNotEmpty;

    return AppSheet(
      title: '授权远端向量回填',
      subtitle: '需明确授权接收方、数据范围与历史回填用途；也可在「个性化与记忆 → 高级设置」中管理',
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '接收方：${widget.profile.name}',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 19 / 13.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_sanitizeEndpointDisplay(widget.profile.baseUrl)} · ${widget.modelId}',
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '预计待回填 ${est.count} 条 · 参考费用 $costLabel',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      color: qy.ink3,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            const QiaoyueSectionHeader(title: '数据范围'),
            const SizedBox(height: 6),
            QiaoyueGroupedCard(
              children: [
                for (final scope in MemoryScopeType.values)
                  QiaoyueSettingsRow(
                    key: ValueKey('embedding-auth-scope-${scope.name}'),
                    icon: QiaoyueIcons.memory,
                    title: '${scope.label}记忆',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _scopes.contains(scope),
                      onChanged: (v) => setState(() {
                        if (v) {
                          _scopes.add(scope);
                        } else {
                          _scopes.remove(scope);
                        }
                      }),
                    ),
                    onTap: () => setState(() {
                      if (_scopes.contains(scope)) {
                        _scopes.remove(scope);
                      } else {
                        _scopes.add(scope);
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const QiaoyueSectionHeader(title: '允许用途'),
            const SizedBox(height: 6),
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.refresh,
                  title: '历史记忆回填',
                  subtitle: '为所选范围已有记忆补齐向量索引',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    value: _allowBackfill,
                    onChanged: (v) => setState(() => _allowBackfill = v),
                  ),
                  onTap: () => setState(() => _allowBackfill = !_allowBackfill),
                ),
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.search,
                  title: '查询文本向量化',
                  subtitle: '检索时将精简查询词发送至该服务',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    value: _allowQuery,
                    onChanged: (v) => setState(() => _allowQuery = v),
                  ),
                  onTap: () => setState(() => _allowQuery = !_allowQuery),
                ),
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.memoryWrite,
                  title: '后续新增记忆自动索引',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    value: _allowNewMemory,
                    onChanged: (v) => setState(() => _allowNewMemory = v),
                  ),
                  onTap: () =>
                      setState(() => _allowNewMemory = !_allowNewMemory),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                OutlinedButton(
                  key: const ValueKey('embedding-auth-open-personalization'),
                  style: AppControlStyle.secondaryOutlined(context),
                  onPressed: () => Navigator.of(context)
                      .pop(const _EmbeddingAuthDecision.openPersonalization()),
                  child: const Text('前往高级设置'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('embedding-auth-confirm'),
                    style: AppControlStyle.inkPrimary(context),
                    onPressed: canConfirm
                        ? () => Navigator.of(context).pop(
                            _EmbeddingAuthDecision.grant(
                              allowQuery: _allowQuery,
                              allowNewMemory: _allowNewMemory,
                              allowBackfill: _allowBackfill,
                              scopes: _scopes,
                            ),
                          )
                        : null,
                    child: const Text('授权并补齐'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

class _CapabilityChip extends StatelessWidget {
  const _CapabilityChip({
    required this.label,
    required this.active,
    this.warning = false,
  });

  final String label;
  final bool active;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final bg = warning
        ? qy.errBg
        : active
        ? qy.readyBg
        : qy.track;
    final fg = warning
        ? qy.err
        : active
        ? qy.ready
        : qy.ink2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          height: 15 / 11.5,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}

class _ModelPickerChoice {
  const _ModelPickerChoice.followMain()
    : followMain = true,
      profile = null,
      model = null;

  const _ModelPickerChoice.model({
    required ProviderProfile this.profile,
    required ProfileModel this.model,
  }) : followMain = false;

  final bool followMain;
  final ProviderProfile? profile;
  final ProfileModel? model;
}

class _ModelRolePickerSheet extends StatelessWidget {
  const _ModelRolePickerSheet({
    required this.role,
    required this.current,
    required this.profiles,
  });

  final ModelRoutingRole role;
  final ModelSelection? current;
  final List<ProviderProfile> profiles;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final groups = <({ProviderProfile profile, List<ProfileModel> models})>[
      for (final profile in profiles)
        if (profile.models.any((m) => m.enabled))
          (
            profile: profile,
            models: profile.models.where((m) => m.enabled).toList(),
          ),
    ];

    return AppSheet(
      title: '选择${role.label}模型',
      subtitle: role.subtitle,
      scrollableChild: false,
      fitContent: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('routing-pick-follow-main'),
                icon: QiaoyueIcons.link,
                title: '跟随主对话模型',
                subtitle: '自动使用当前对话所选模型',
                showChevron: false,
                trailing: current == null
                    ? QiaoyueIcon(
                        QiaoyueIcons.confirm,
                        size: 18,
                        color: qy.accent,
                      )
                    : null,
                onTap: () =>
                    Navigator.of(context)
                        .pop(const _ModelPickerChoice.followMain()),
              ),
            ],
          ),
          if (groups.isEmpty) ...[
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '暂无已启用的服务商模型，先在「服务商与模型」中添加或启用模型。',
                style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
              ),
            ),
          ] else ...[
            for (final group in groups) ...[
              const SizedBox(height: 14),
              QiaoyueSectionHeader(title: group.profile.name),
              const SizedBox(height: 6),
              QiaoyueGroupedCard(
                children: [
                  for (final model in group.models)
                    _ModelOptionRow(
                      profile: group.profile,
                      model: model,
                      selected:
                          current?.profileId == group.profile.id &&
                          current?.modelId == model.id,
                      onTap: () => Navigator.of(context).pop(
                        _ModelPickerChoice.model(
                          profile: group.profile,
                          model: model,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _ModelOptionRow extends StatelessWidget {
  const _ModelOptionRow({
    required this.profile,
    required this.model,
    required this.selected,
    required this.onTap,
  });

  final ProviderProfile profile;
  final ProfileModel model;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final caps = <String>[
      if (model.supportsTools) '工具',
      if (model.supportsImages) '视觉',
      if (model.supportsAudio) '音频',
      if (model.supportsVideo) '视频',
      if (model.supportsReasoning) '思考',
    ].join(' · ');
    final subtitle = caps.isEmpty ? model.id : '${model.id} · $caps';
    return InkWell(
      key: ValueKey('routing-option-${profile.id}-${model.id}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      model.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 20 / 14.5,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                QiaoyueIcon(QiaoyueIcons.confirm, size: 18, color: qy.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReasoningEffortSheet extends StatelessWidget {
  const _ReasoningEffortSheet({
    required this.title,
    required this.current,
    required this.supportedEfforts,
  });

  final String title;
  final ReasoningEffort current;
  final List<ReasoningEffort> supportedEfforts;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: title,
      scrollableChild: false,
      fitContent: true,
      child: QiaoyueGroupedCard(
        children: [
          for (final effort in supportedEfforts)
            QiaoyueSettingsRow(
              key: ValueKey('routing-effort-option-${effort.name}'),
              icon: QiaoyueIcons.reasoning,
              title: effort.label,
              showChevron: false,
              trailing: current == effort
                  ? QiaoyueIcon(
                      QiaoyueIcons.confirm,
                      size: 18,
                      color: qy.accent,
                    )
                  : null,
              onTap: () => Navigator.of(context).pop(effort),
            ),
        ],
      ),
    );
  }
}

bool _isEmbeddingProtocolSupported(ApiProtocol protocol) =>
    protocol != ApiProtocol.anthropicMessages;

String _protocolLabel(ApiProtocol protocol) => switch (protocol) {
  ApiProtocol.openaiCompletions => 'OpenAI 兼容',
  ApiProtocol.openaiResponses => 'OpenAI Responses',
  ApiProtocol.googleGenerativeAi => 'Google Generative AI',
  ApiProtocol.anthropicMessages => 'Anthropic Messages',
};

String _sanitizeEndpointDisplay(String baseUrl) {
  final uri = Uri.tryParse(baseUrl.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return '自定义端点';
  }
  final portPart = uri.hasPort ? ':${uri.port}' : '';
  final pathPart = uri.path.replaceAll(RegExp(r'/+$'), '');
  return '${uri.scheme}://${uri.host}$portPart$pathPart';
}
