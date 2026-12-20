/// API 协议类型。
///
/// 协议与服务商正交：一个协议实现被多个服务商预设复用，
/// 服务商差异声明为数据（预设 / compat），不写分支。
enum ApiProtocol {
  /// OpenAI 兼容 chat/completions（DeepSeek、Ollama、自定义网关等）。
  openaiCompletions,

  /// OpenAI Responses API（/responses）。
  openaiResponses,

  /// Anthropic Messages API（/v1/messages）。
  anthropicMessages,

  /// Google Generative AI（/v1beta models:streamGenerateContent）。
  googleGenerativeAi;

  /// 面向日志与提示文案的标准协议名称。
  String get displayLabel => switch (this) {
    ApiProtocol.openaiCompletions => 'OpenAI Chat Completions',
    ApiProtocol.openaiResponses => 'OpenAI Responses',
    ApiProtocol.anthropicMessages => 'Anthropic Messages',
    ApiProtocol.googleGenerativeAi => 'Google Generative AI',
  };

  /// 协议是否支持原生音频输入（Anthropic Messages 暂不支持原生音频块）。
  bool get supportsNativeAudio => this != ApiProtocol.anthropicMessages;

  /// 协议是否支持原生视频输入（OpenAI Responses 走 client-side video_read 闭环，
  /// OpenAI Chat Completions 走 video_url，Google 走 inline_data；仅 Anthropic Messages 暂不支持）。
  bool get supportsNativeVideo => this != ApiProtocol.anthropicMessages;
}

/// 从持久化的 name 还原协议，未知值回退到 OpenAI 兼容（老数据行为）。
ApiProtocol apiProtocolFromName(String name) {
  for (final protocol in ApiProtocol.values) {
    if (protocol.name == name) {
      return protocol;
    }
  }
  return ApiProtocol.openaiCompletions;
}
