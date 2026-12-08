import '../../features/chat/chat_model_selection.dart';
import 'model_selection.dart';
import 'provider_profile.dart';
import 'reasoning_effort.dart';

/// 按任务用途分派的模型角色（主对话由会话 / 助手 / 全局默认链路单独管理）。
enum ModelRoutingRole {
  /// 上下文滚动压缩摘要与会话自动标题。
  summaryAndTitle,

  /// `delegate_task` 单子代理执行模型。
  subagent;

  String get label => switch (this) {
    ModelRoutingRole.summaryAndTitle => '摘要与标题',
    ModelRoutingRole.subagent => '子代理',
  };

  String get subtitle => switch (this) {
    ModelRoutingRole.summaryAndTitle => '上下文压缩摘要与会话自动标题',
    ModelRoutingRole.subagent => '委派子任务（delegate_task）默认使用的模型',
  };
}

/// 持久化在设置中的按用途模型路由配置；角色绑定为 null 表示跟随当前主对话模型。
class ModelRoutingConfig {
  const ModelRoutingConfig({
    this.summaryAndTitle,
    this.subagent,
    this.subagentDefaultMaxTurns = defaultSubagentMaxTurns,
  });

  static const int defaultSubagentMaxTurns = 12;
  static const int minSubagentMaxTurns = 4;
  static const int maxSubagentMaxTurns = 24;

  final ModelSelection? summaryAndTitle;
  final ModelSelection? subagent;

  /// 子代理单次委派的默认轮次上限（仍受父任务剩余预算约束）。
  final int subagentDefaultMaxTurns;

  bool get isAllFollowingMain => summaryAndTitle == null && subagent == null;

  ModelSelection? bindingFor(ModelRoutingRole role) => switch (role) {
    ModelRoutingRole.summaryAndTitle => summaryAndTitle,
    ModelRoutingRole.subagent => subagent,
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
  };

  ModelRoutingConfig copyWith({
    ModelSelection? summaryAndTitle,
    bool clearSummaryAndTitle = false,
    ModelSelection? subagent,
    bool clearSubagent = false,
    int? subagentDefaultMaxTurns,
  }) => ModelRoutingConfig(
    summaryAndTitle: clearSummaryAndTitle
        ? null
        : summaryAndTitle ?? this.summaryAndTitle,
    subagent: clearSubagent ? null : subagent ?? this.subagent,
    subagentDefaultMaxTurns: _clampMaxTurns(
      subagentDefaultMaxTurns ?? this.subagentDefaultMaxTurns,
    ),
  );

  Map<String, dynamic> toJson() => {
    if (summaryAndTitle != null) 'summaryAndTitle': summaryAndTitle!.toJson(),
    if (subagent != null) 'subagent': subagent!.toJson(),
    'subagentDefaultMaxTurns': subagentDefaultMaxTurns,
  };

  factory ModelRoutingConfig.fromJson(Map<String, dynamic> json) =>
      ModelRoutingConfig(
        summaryAndTitle: _parseSelection(json['summaryAndTitle']),
        subagent: _parseSelection(json['subagent']),
        subagentDefaultMaxTurns: _clampMaxTurns(
          json['subagentDefaultMaxTurns'] is int
              ? json['subagentDefaultMaxTurns'] as int
              : defaultSubagentMaxTurns,
        ),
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

  static int _clampMaxTurns(int value) {
    if (value < minSubagentMaxTurns) return minSubagentMaxTurns;
    if (value > maxSubagentMaxTurns) return maxSubagentMaxTurns;
    return value;
  }

  @override
  bool operator ==(Object other) =>
      other is ModelRoutingConfig &&
      other.subagentDefaultMaxTurns == subagentDefaultMaxTurns &&
      _selectionEquals(other.summaryAndTitle, summaryAndTitle) &&
      _selectionEquals(other.subagent, subagent);

  @override
  int get hashCode => Object.hash(
    subagentDefaultMaxTurns,
    summaryAndTitle?.profileId,
    summaryAndTitle?.modelId,
    summaryAndTitle?.reasoningEffort,
    subagent?.profileId,
    subagent?.modelId,
    subagent?.reasoningEffort,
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
/// - 未绑定（null）→ 显式跟随 [mainSelection]；
/// - 已绑定 → 查找对应服务商与模型；若原服务商已删、模型被移除或停用，返回
///   [ModelRoleResolutionStatus.unavailable]，不隐式切换到其他协议或模型。
ResolvedModelRole resolveModelRole({
  required ModelRoutingRole role,
  required ModelRoutingConfig routing,
  required List<ProviderProfile> profiles,
  ChatModelSelection? mainSelection,
}) {
  final binding = routing.bindingFor(role);
  if (binding == null) {
    return ResolvedModelRole.followingMain(
      role: role,
      selection: mainSelection,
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
  if (profile.models.isNotEmpty && matchedModel == null) {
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
  );
  // 切换至不支持推理的模型时，推理等级归零，不向网关发送非法推理参数。
  final effectiveEffort = described.supportsReasoning
      ? described.effort
      : ReasoningEffort.off;
  return ResolvedModelRole.resolved(
    role: role,
    configuredBinding: binding,
    selection: ChatModelSelection(
      profile: described.profile,
      model: described.model,
      supportsReasoning: described.supportsReasoning,
      supportsImages: described.supportsImages,
      supportsTools: described.supportsTools,
      effort: effectiveEffort,
    ),
  );
}
