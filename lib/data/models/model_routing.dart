import '../../features/chat/chat_model_selection.dart';
import 'model_catalog.dart';
import 'model_selection.dart';
import 'provider_profile.dart';
import 'reasoning_effort.dart';

/// 按任务用途分派的模型角色（主对话由会话 / 助手 / 全局默认链路单独管理）。
enum ModelRoutingRole {
  /// 上下文滚动压缩摘要与会话自动标题。
  summaryAndTitle,

  /// `delegate_task` 单子代理执行模型。
  subagent,

  /// 后台长期记忆整理（Dreaming）与个人摘要增量归纳。
  memoryConsolidation,

  /// 长期记忆向量索引与混合检索嵌入模型（须显式绑定，不跟随聊天主模型）。
  memoryEmbedding;

  String get label => switch (this) {
    ModelRoutingRole.summaryAndTitle => '摘要与标题',
    ModelRoutingRole.subagent => '子代理',
    ModelRoutingRole.memoryConsolidation => '记忆整理',
    ModelRoutingRole.memoryEmbedding => '记忆向量',
  };

  String get subtitle => switch (this) {
    ModelRoutingRole.summaryAndTitle => '上下文压缩摘要与会话自动标题',
    ModelRoutingRole.subagent => '委派子任务（delegate_task）默认使用的模型',
    ModelRoutingRole.memoryConsolidation => '后台记忆整理与个人摘要增量归纳',
    ModelRoutingRole.memoryEmbedding => '记忆与检索词的向量化模型，需显式绑定',
  };

  /// 是否允许在未绑定时跟随主对话模型。
  bool get supportsFollowMain => this != ModelRoutingRole.memoryEmbedding;
}

/// 持久化在设置中的按用途模型路由配置；聊天类角色为 null 表示跟随主模型，向量角色为 null 表示未启用。
class ModelRoutingConfig {
  const ModelRoutingConfig({
    this.summaryAndTitle,
    this.subagent,
    this.memoryConsolidation,
    this.memoryEmbedding,
    this.memoryEmbeddingOutputDimension,
    this.subagentDefaultMaxTurns = defaultSubagentMaxTurns,
    this.memoryConsolidationMigrated = false,
    this.embeddingConfigVersion = 1,
  });

  /// 0 表示不限轮次（与主对话 `AgentRun.defaultMaxTurns = 0` 一致）。
  static const int defaultSubagentMaxTurns = 0;
  static const int maxSubagentMaxTurns = 200;

  final ModelSelection? summaryAndTitle;
  final ModelSelection? subagent;
  final ModelSelection? memoryConsolidation;
  final ModelSelection? memoryEmbedding;

  /// 可选自定义向量输出维度（部分 OpenAI / Google 向量模型支持显式维度参数）。
  final int? memoryEmbeddingOutputDimension;

  /// 子代理单次委派的轮次安全阀；0 表示不限，正数表示上限（仍受父任务剩余预算约束）。
  final int subagentDefaultMaxTurns;

  /// 是否已从旧版 `DreamingConfig.modelSelection` 幂等迁移至 [memoryConsolidation]。
  final bool memoryConsolidationMigrated;

  /// 向量路由配置版本号：每次切换或清空向量模型时单调递增，阻止迟到异步任务写回旧结果。
  final int embeddingConfigVersion;

  bool get isAllFollowingMain =>
      summaryAndTitle == null &&
      subagent == null &&
      memoryConsolidation == null &&
      memoryEmbedding == null;

  ModelSelection? bindingFor(ModelRoutingRole role) => switch (role) {
    ModelRoutingRole.summaryAndTitle => summaryAndTitle,
    ModelRoutingRole.subagent => subagent,
    ModelRoutingRole.memoryConsolidation => memoryConsolidation,
    ModelRoutingRole.memoryEmbedding => memoryEmbedding,
  };

  ModelRoutingConfig withBinding(
    ModelRoutingRole role,
    ModelSelection? selection,
  ) => switch (role) {
    ModelRoutingRole.summaryAndTitle => copyWith(
      summaryAndTitle: selection,
      clearSummaryAndTitle: selection == null,
    ),
    ModelRoutingRole.subagent => copyWith(
      subagent: selection,
      clearSubagent: selection == null,
    ),
    ModelRoutingRole.memoryConsolidation => copyWith(
      memoryConsolidation: selection,
      clearMemoryConsolidation: selection == null,
      memoryConsolidationMigrated: true,
    ),
    ModelRoutingRole.memoryEmbedding => copyWith(
      memoryEmbedding: selection,
      clearMemoryEmbedding: selection == null,
      embeddingConfigVersion: _selectionEquals(memoryEmbedding, selection)
          ? embeddingConfigVersion
          : embeddingConfigVersion + 1,
    ),
  };

  ModelRoutingConfig copyWith({
    ModelSelection? summaryAndTitle,
    bool clearSummaryAndTitle = false,
    ModelSelection? subagent,
    bool clearSubagent = false,
    ModelSelection? memoryConsolidation,
    bool clearMemoryConsolidation = false,
    ModelSelection? memoryEmbedding,
    bool clearMemoryEmbedding = false,
    int? memoryEmbeddingOutputDimension,
    bool clearMemoryEmbeddingOutputDimension = false,
    int? subagentDefaultMaxTurns,
    bool? memoryConsolidationMigrated,
    int? embeddingConfigVersion,
  }) => ModelRoutingConfig(
    summaryAndTitle: clearSummaryAndTitle
        ? null
        : summaryAndTitle ?? this.summaryAndTitle,
    subagent: clearSubagent ? null : subagent ?? this.subagent,
    memoryConsolidation: clearMemoryConsolidation
        ? null
        : memoryConsolidation ?? this.memoryConsolidation,
    memoryEmbedding: clearMemoryEmbedding
        ? null
        : memoryEmbedding ?? this.memoryEmbedding,
    memoryEmbeddingOutputDimension: clearMemoryEmbeddingOutputDimension
        ? null
        : (memoryEmbeddingOutputDimension ??
              this.memoryEmbeddingOutputDimension),
    subagentDefaultMaxTurns: _clampMaxTurns(
      subagentDefaultMaxTurns ?? this.subagentDefaultMaxTurns,
    ),
    memoryConsolidationMigrated:
        memoryConsolidationMigrated ?? this.memoryConsolidationMigrated,
    embeddingConfigVersion:
        embeddingConfigVersion ?? this.embeddingConfigVersion,
  );

  Map<String, dynamic> toJson() => {
    if (summaryAndTitle != null) 'summaryAndTitle': summaryAndTitle!.toJson(),
    if (subagent != null) 'subagent': subagent!.toJson(),
    if (memoryConsolidation != null)
      'memoryConsolidation': memoryConsolidation!.toJson(),
    if (memoryEmbedding != null) 'memoryEmbedding': memoryEmbedding!.toJson(),
    if (memoryEmbeddingOutputDimension != null)
      'memoryEmbeddingOutputDimension': memoryEmbeddingOutputDimension,
    'subagentDefaultMaxTurns': subagentDefaultMaxTurns,
    if (memoryConsolidationMigrated) 'memoryConsolidationMigrated': true,
    'embeddingConfigVersion': embeddingConfigVersion,
  };

  factory ModelRoutingConfig.fromJson(Map<String, dynamic> json) =>
      ModelRoutingConfig(
        summaryAndTitle: _parseSelection(json['summaryAndTitle']),
        subagent: _parseSelection(json['subagent']),
        memoryConsolidation: _parseSelection(json['memoryConsolidation']),
        memoryEmbedding: _parseSelection(json['memoryEmbedding']),
        memoryEmbeddingOutputDimension: _parsePositiveInt(
          json['memoryEmbeddingOutputDimension'],
        ),
        subagentDefaultMaxTurns: _clampMaxTurns(
          json['subagentDefaultMaxTurns'] is int
              ? json['subagentDefaultMaxTurns'] as int
              : defaultSubagentMaxTurns,
        ),
        memoryConsolidationMigrated:
            json['memoryConsolidationMigrated'] as bool? ?? false,
        embeddingConfigVersion:
            _parsePositiveInt(json['embeddingConfigVersion']) ?? 1,
      );

  static ModelSelection? _parseSelection(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final profileId = map['profileId'];
    final modelId = map['modelId'];
    if (profileId is! String ||
        profileId.trim().isEmpty ||
        modelId is! String ||
        modelId.trim().isEmpty) {
      return null;
    }
    return ModelSelection.fromJson(map);
  }

  static int? _parsePositiveInt(Object? raw) {
    if (raw is! num) return null;
    final v = raw.toInt();
    return v > 0 ? v : null;
  }

  static int _clampMaxTurns(int value) {
    if (value <= 0) return 0;
    if (value > maxSubagentMaxTurns) return maxSubagentMaxTurns;
    return value;
  }

  @override
  bool operator ==(Object other) =>
      other is ModelRoutingConfig &&
      other.subagentDefaultMaxTurns == subagentDefaultMaxTurns &&
      other.memoryEmbeddingOutputDimension == memoryEmbeddingOutputDimension &&
      other.memoryConsolidationMigrated == memoryConsolidationMigrated &&
      other.embeddingConfigVersion == embeddingConfigVersion &&
      _selectionEquals(other.summaryAndTitle, summaryAndTitle) &&
      _selectionEquals(other.subagent, subagent) &&
      _selectionEquals(other.memoryConsolidation, memoryConsolidation) &&
      _selectionEquals(other.memoryEmbedding, memoryEmbedding);

  @override
  int get hashCode => Object.hash(
    subagentDefaultMaxTurns,
    memoryEmbeddingOutputDimension,
    memoryConsolidationMigrated,
    embeddingConfigVersion,
    summaryAndTitle?.profileId,
    summaryAndTitle?.modelId,
    summaryAndTitle?.reasoningEffort,
    subagent?.profileId,
    subagent?.modelId,
    subagent?.reasoningEffort,
    memoryConsolidation?.profileId,
    memoryConsolidation?.modelId,
    memoryConsolidation?.reasoningEffort,
    memoryEmbedding?.profileId,
    memoryEmbedding?.modelId,
  );
}

bool _selectionEquals(ModelSelection? a, ModelSelection? b) =>
    a?.profileId == b?.profileId &&
    a?.modelId == b?.modelId &&
    a?.reasoningEffort == b?.reasoningEffort;

/// 角色路由解析状态：区分跟随主模型、明确命中可用模型、以及配置失效（不隐式降级）。
enum ModelRoleResolutionStatus { followingMain, resolved, unavailable }

class ResolvedModelRole {
  const ResolvedModelRole._({
    required this.role,
    required this.status,
    this.selection,
    this.configuredBinding,
    this.unavailableReason,
  });

  const ResolvedModelRole.followingMain({
    required ModelRoutingRole role,
    required ChatModelSelection? selection,
  }) : this._(
         role: role,
         status: ModelRoleResolutionStatus.followingMain,
         selection: selection,
       );

  const ResolvedModelRole.resolved({
    required ModelRoutingRole role,
    required ChatModelSelection selection,
    required ModelSelection configuredBinding,
  }) : this._(
         role: role,
         status: ModelRoleResolutionStatus.resolved,
         selection: selection,
         configuredBinding: configuredBinding,
       );

  const ResolvedModelRole.unavailable({
    required ModelRoutingRole role,
    required ModelSelection configuredBinding,
    required String reason,
  }) : this._(
         role: role,
         status: ModelRoleResolutionStatus.unavailable,
         configuredBinding: configuredBinding,
         unavailableReason: reason,
       );

  final ModelRoutingRole role;
  final ModelRoleResolutionStatus status;
  final ChatModelSelection? selection;
  final ModelSelection? configuredBinding;
  final String? unavailableReason;

  bool get isFollowingMain => status == ModelRoleResolutionStatus.followingMain;
  bool get isResolved => status == ModelRoleResolutionStatus.resolved;
  bool get isUnavailable => status == ModelRoleResolutionStatus.unavailable;
}

/// 将 [role] 解析为实际运行的 [ChatModelSelection]，并按目标模型重新计算能力与推理等级。
///
/// 规则：
/// - 未绑定（null）→ 聊天类角色跟随 [mainSelection]；向量角色返回无绑定状态（不跟随聊天模型）；
/// - 已绑定 → 查找对应服务商与模型；若原服务商已删、模型被移除或停用，返回
///   [ModelRoleResolutionStatus.unavailable]，不隐式切换到其他协议或模型。
///   （对于 [ModelRoutingRole.memoryEmbedding]，允许自定义向量模型 ID 不在聊天模型清单内，
///   但若清单中存在同名条目且被明确停用，仍视为不可用。）
ResolvedModelRole resolveModelRole({
  required ModelRoutingRole role,
  required ModelRoutingConfig routing,
  required List<ProviderProfile> profiles,
  ChatModelSelection? mainSelection,
  ModelCatalog? catalog,
}) {
  final binding = routing.bindingFor(role);
  if (binding == null) {
    return ResolvedModelRole.followingMain(
      role: role,
      selection: role.supportsFollowMain ? mainSelection : null,
    );
  }
  final profile = profiles
      .where((entry) => entry.id == binding.profileId)
      .firstOrNull;
  if (profile == null) {
    return ResolvedModelRole.unavailable(
      role: role,
      configuredBinding: binding,
      reason: '所选服务商已不存在',
    );
  }
  final matchedModel = profile.models
      .where((entry) => entry.id == binding.modelId)
      .firstOrNull;
  if (matchedModel != null && !matchedModel.enabled) {
    return ResolvedModelRole.unavailable(
      role: role,
      configuredBinding: binding,
      reason: '所选模型「${matchedModel.label}」已停用',
    );
  }
  if (role != ModelRoutingRole.memoryEmbedding &&
      profile.models.isNotEmpty &&
      matchedModel == null) {
    return ResolvedModelRole.unavailable(
      role: role,
      configuredBinding: binding,
      reason: '所选模型「${binding.modelId}」已从服务商移除',
    );
  }
  final described = describeChatModelSelection(
    profile: profile,
    model: binding.modelId,
    effort: binding.reasoningEffort,
    catalog: catalog,
  );
  // 向量模型或不支持推理的模型，推理等级归零，不向网关发送非法推理参数；
  // 聊天/摘要/子代理/记忆整理均沿用按目标模型支持范围夹逼后的生效等级。
  final effectiveEffort =
      (role == ModelRoutingRole.memoryEmbedding || !described.supportsReasoning)
      ? ReasoningEffort.off
      : described.effort;
  return ResolvedModelRole.resolved(
    role: role,
    configuredBinding: binding,
    selection: ChatModelSelection(
      profile: described.profile,
      model: described.model,
      supportsReasoning: described.supportsReasoning,
      supportedReasoningEfforts: described.supportedReasoningEfforts,
      supportsImages: described.supportsImages,
      supportsAudio: described.supportsAudio,
      supportsVideo: described.supportsVideo,
      supportsTools: described.supportsTools,
      effort: effectiveEffort,
    ),
  );
}
