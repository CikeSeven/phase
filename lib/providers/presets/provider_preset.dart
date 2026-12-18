import '../../data/models/api_protocol.dart';

/// 服务商预设：协议与 Base URL 的声明式数据。
///
/// 协议与服务商正交——预设只是「protocol + baseUrl + 展示信息」，
/// 不含任何分支逻辑。
class ProviderPreset {
  const ProviderPreset({
    required this.id,
    required this.name,
    required this.protocol,
    required this.baseUrl,
    this.protocolBaseUrls = const {},
    this.requiresApiKey = true,
    this.note,
  });

  final String id;
  final String name;
  final ApiProtocol protocol;
  final String baseUrl;

  /// 多协议网关按协议区分的官方基础地址（如 OpenCode 的 OpenAI / Anthropic / Gemini 路径）。
  final Map<ApiProtocol, String> protocolBaseUrls;

  /// 本地服务（如 Ollama）不需要 API Key，表单隐藏 Key 输入。
  final bool requiresApiKey;
  final String? note;

  /// 返回指定协议对应的预设基础地址；未单独声明时回退 [baseUrl]。
  String baseUrlForProtocol(ApiProtocol target) =>
      protocolBaseUrls[target] ?? baseUrl;

  /// 判断给定地址是否为本预设声明的官方基础地址（忽略末尾斜杠）。
  bool isDefaultBaseUrl(String rawUrl) {
    final normalized = _trimTrailingSlashes(rawUrl.trim());
    if (normalized.isEmpty) return false;
    if (_trimTrailingSlashes(baseUrl) == normalized) return true;
    return protocolBaseUrls.values.any(
      (candidate) => _trimTrailingSlashes(candidate) == normalized,
    );
  }
}

String _trimTrailingSlashes(String value) {
  var end = value.length;
  while (end > 0 && value.codeUnitAt(end - 1) == 0x2F) {
    end--;
  }
  return value.substring(0, end);
}

/// 内置服务商预设。id 必须唯一。
const providerPresets = <ProviderPreset>[
  ProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    protocol: ApiProtocol.openaiResponses,
    baseUrl: 'https://api.openai.com/v1',
  ),
  ProviderPreset(
    id: 'anthropic',
    name: 'Anthropic',
    protocol: ApiProtocol.anthropicMessages,
    baseUrl: 'https://api.anthropic.com',
  ),
  ProviderPreset(
    id: 'google',
    name: 'Google',
    protocol: ApiProtocol.googleGenerativeAi,
    baseUrl: 'https://generativelanguage.googleapis.com',
  ),
  ProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.deepseek.com',
  ),
  ProviderPreset(
    id: 'moonshot',
    name: 'Moonshot',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.moonshot.cn/v1',
  ),
  ProviderPreset(
    id: 'moonshot-intl',
    name: 'Moonshot 国际版',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.moonshot.ai/v1',
  ),
  ProviderPreset(
    id: 'zhipu',
    name: '智谱',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
  ),
  ProviderPreset(
    id: 'zai',
    name: 'Z.AI（智谱国际版）',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.z.ai/api/paas/v4',
  ),
  ProviderPreset(
    id: 'qwen',
    name: '阿里云百炼',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
  ),
  ProviderPreset(
    id: 'siliconflow',
    name: '硅基流动',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.siliconflow.cn/v1',
  ),
  ProviderPreset(
    id: 'minimax',
    name: 'MiniMax',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.minimax.io/v1',
  ),
  ProviderPreset(
    id: 'minimax-cn',
    name: 'MiniMax 国内版',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.minimaxi.com/v1',
  ),
  ProviderPreset(
    id: 'opencode',
    name: 'OpenCode',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://opencode.ai/inference/openai/v1',
    protocolBaseUrls: {
      ApiProtocol.openaiCompletions: 'https://opencode.ai/inference/openai/v1',
      ApiProtocol.openaiResponses: 'https://opencode.ai/inference/openai/v1',
      ApiProtocol.anthropicMessages: 'https://opencode.ai/inference/anthropic',
      ApiProtocol.googleGenerativeAi: 'https://opencode.ai/inference/google',
    },
  ),
  ProviderPreset(
    id: 'opencode-go',
    name: 'OpenCode Go',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://opencode.ai/inference/go/openai/v1',
    protocolBaseUrls: {
      ApiProtocol.openaiCompletions:
          'https://opencode.ai/inference/go/openai/v1',
      ApiProtocol.openaiResponses: 'https://opencode.ai/inference/go/openai/v1',
      ApiProtocol.anthropicMessages:
          'https://opencode.ai/inference/go/anthropic',
      ApiProtocol.googleGenerativeAi: 'https://opencode.ai/inference/go/google',
    },
  ),
  ProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://openrouter.ai/api/v1',
  ),
  ProviderPreset(
    id: 'groq',
    name: 'Groq',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.groq.com/openai/v1',
  ),
  ProviderPreset(
    id: 'xai',
    name: 'xAI',
    protocol: ApiProtocol.openaiResponses,
    baseUrl: 'https://api.x.ai/v1',
  ),
  ProviderPreset(
    id: 'mistral',
    name: 'Mistral',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.mistral.ai/v1',
  ),
  ProviderPreset(
    id: 'cerebras',
    name: 'Cerebras',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.cerebras.ai/v1',
  ),
  ProviderPreset(
    id: 'together',
    name: 'Together',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.together.ai/v1',
  ),
  ProviderPreset(
    id: 'fireworks',
    name: 'Fireworks',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://api.fireworks.ai/inference/v1',
  ),
  ProviderPreset(
    id: 'nvidia',
    name: 'NVIDIA',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://integrate.api.nvidia.com/v1',
  ),
  ProviderPreset(
    id: 'huggingface',
    name: 'Hugging Face',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://router.huggingface.co/v1',
  ),
  ProviderPreset(
    id: 'baseten',
    name: 'Baseten',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://inference.baseten.co/v1',
  ),
  ProviderPreset(
    id: 'vercel-ai-gateway',
    name: 'Vercel AI Gateway',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://ai-gateway.vercel.sh/v1',
  ),
  ProviderPreset(
    id: 'ollama',
    name: 'Ollama',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'http://localhost:11434/v1',
    requiresApiKey: false,
    note: '本地服务，无需 API Key',
  ),
  ProviderPreset(
    id: 'custom',
    name: '自定义 API',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: '',
  ),
];

/// 按 id 查预设；未知 id 回退 custom（老数据行为）。
ProviderPreset presetById(String id) {
  for (final preset in providerPresets) {
    if (preset.id == id) {
      return preset;
    }
  }
  return providerPresets.last;
}
