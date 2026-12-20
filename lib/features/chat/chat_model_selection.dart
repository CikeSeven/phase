import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';

/// 当前生效的「服务商 × 模型 × 推理等级」组合。
class ChatModelSelection {
  const ChatModelSelection({
    required this.profile,
    required this.model,
    required this.supportsReasoning,
    required this.supportsImages,
    this.supportsAudio = false,
    this.supportsVideo = false,
    required this.supportsTools,
    required this.effort,
  });

  final ProviderProfile profile;
  final String model;

  /// 当前模型是否声明支持推理；false 时 effort 不下发。
  final bool supportsReasoning;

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
}) {
  final configured = profile.models
      .where((candidate) => candidate.id == model)
      .firstOrNull;
  return ChatModelSelection(
    profile: profile,
    model: model,
    effort: effort,
    supportsReasoning: configured?.supportsReasoning ?? true,
    supportsImages: configured?.supportsImages ?? true,
    supportsAudio: configured?.supportsAudio ?? false,
    supportsVideo: configured?.supportsVideo ?? false,
    supportsTools: configured?.supportsTools ?? true,
  );
}
