import '../../data/models/model_catalog.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';

/// 当前生效的「服务商 × 模型 × 推理等级」组合。
class ChatModelSelection {
  ChatModelSelection({
    required this.profile,
    required this.model,
    required this.supportsReasoning,
    required this.supportsImages,
    this.supportsAudio = false,
    this.supportsVideo = false,
    required this.supportsTools,
    required this.effort,
    List<ReasoningEffort>? supportedReasoningEfforts,
    ModelCatalog? catalog,
  }) : supportedReasoningEfforts =
           supportedReasoningEfforts ??
           (supportsReasoning
               ? resolveCatalogReasoningEfforts(
                   presetId: profile.presetId,
                   modelId: model,
                   supportsReasoning: true,
                   userReasoningEfforts: profile.models
                       .where((candidate) => candidate.id == model)
                       .firstOrNull
                       ?.reasoningEfforts,
                   catalog: catalog,
                 )
               : const []);

  final ProviderProfile profile;
  final String model;

  /// 当前模型是否声明支持推理；false 时 effort 不下发。
  final bool supportsReasoning;

  /// 当前模型可选的推理等级范围；不支持推理时为空列表。
  final List<ReasoningEffort> supportedReasoningEfforts;

  /// 当前模型是否声明支持工具调用；false 时不下发工具定义。
  final bool supportsTools;

  /// 当前模型是否声明支持图片输入；false 时附件入口拦截图片。
  final bool supportsImages;

  /// 当前模型是否声明支持原生音频输入；默认关闭，避免向不支持音频的端点发送非法音频块。
  final bool supportsAudio;

  /// 当前模型是否声明支持原生视频输入；默认关闭，超限或不支持时自动降级为路径引用。
  final bool supportsVideo;

  final ReasoningEffort effort;
}

ChatModelSelection describeChatModelSelection({
  required ProviderProfile profile,
  required String model,
  required ReasoningEffort effort,
  ModelCatalog? catalog,
}) {
  final configured = profile.models
      .where((candidate) => candidate.id == model)
      .firstOrNull;
  final catalogModalities = configured == null
      ? catalog?.lookupInputModalities(profile.presetId, model)
      : null;
  final supportsReasoning =
      configured?.supportsReasoning ??
      catalog?.lookupSupportsReasoning(profile.presetId, model) ??
      true;
  final supportedEfforts = resolveCatalogReasoningEfforts(
    presetId: profile.presetId,
    modelId: model,
    supportsReasoning: supportsReasoning,
    userReasoningEfforts: configured?.reasoningEfforts,
    catalog: catalog,
  );
  final effectiveEffort = supportedEfforts.isEmpty
      ? ReasoningEffort.off
      : clampReasoningEffort(effort, supportedEfforts);
  return ChatModelSelection(
    profile: profile,
    model: model,
    effort: effectiveEffort,
    supportsReasoning: supportsReasoning,
    supportedReasoningEfforts: supportedEfforts,
    supportsImages:
        configured?.supportsImages ?? catalogModalities?.image ?? true,
    supportsAudio:
        configured?.supportsAudio ?? catalogModalities?.audio ?? false,
    supportsVideo:
        configured?.supportsVideo ?? catalogModalities?.video ?? false,
    supportsTools: configured?.supportsTools ?? true,
  );
}
