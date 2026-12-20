import 'package:json_annotation/json_annotation.dart';

part 'openai_compat.g.dart';

/// reasoningEffort 在 OpenAI 兼容协议里的下发格式。
enum ThinkingFormat {
  /// 顶层 `reasoning_effort: minimal|low|medium|high`（off 不下发）。
  openai,

  /// `reasoning: {effort}`（off → `reasoning: {effort: none}`）。
  openrouter,

  /// `thinking: {type: enabled|disabled}`（DeepSeek，无等级之分）。
  deepseek,

  /// 顶层 `enable_thinking: bool`（off/low → false，其余 true）。
  qwen,
}

/// OpenAI 兼容协议的差异声明。
///
/// 服务商差异是数据而不是分支：默认值按 baseUrl 嗅探，profile 可覆盖。
@JsonSerializable()
class OpenAiCompat {
  const OpenAiCompat({
    this.maxTokensField = 'max_completion_tokens',
    this.supportsDeveloperRole = true,
    this.thinkingFormat = ThinkingFormat.openai,
    this.supportsStreamIncludeUsage = true,
    this.supportsReasoningEffortNone = false,
  });

  /// 请求里 max tokens 的字段名：`max_tokens` | `max_completion_tokens`。
  final String maxTokensField;

  /// system 消息是否映射为 `developer` 角色。
  final bool supportsDeveloperRole;

  final ThinkingFormat thinkingFormat;

  /// 流式请求是否附带 `stream_options: {"include_usage": true}` 以回传缓存与用量统计。
  @JsonKey(defaultValue: true)
  final bool supportsStreamIncludeUsage;

  /// 在 [ThinkingFormat.openai] 下，关闭推理时是否显式下发 `reasoning_effort: "none"`。
  /// OpenCode 等默认开启推理的网关需要显式 `"none"` 才能关闭思考，否则标题生成等短预算请求会被思考耗尽。
  @JsonKey(defaultValue: false)
  final bool supportsReasoningEffortNone;

  /// 按 baseUrl 主机名嗅探默认 compat（覆盖常见推理服务商）。
  static OpenAiCompat sniff(String baseUrl) {
    final host = _normalizedHost(baseUrl);
    if (host == 'api.deepseek.com') {
      return const OpenAiCompat(
        maxTokensField: 'max_tokens',
        supportsDeveloperRole: false,
        thinkingFormat: ThinkingFormat.deepseek,
      );
    }
    if (host == 'openrouter.ai' || host.endsWith('.openrouter.ai')) {
      return const OpenAiCompat(
        supportsDeveloperRole: false,
        thinkingFormat: ThinkingFormat.openrouter,
      );
    }
    if (host == 'opencode.ai' || host.endsWith('.opencode.ai')) {
      return const OpenAiCompat(
        maxTokensField: 'max_tokens',
        supportsDeveloperRole: false,
        supportsReasoningEffortNone: true,
      );
    }
    if (host == 'api.moonshot.cn' || host == 'api.moonshot.ai') {
      return const OpenAiCompat(maxTokensField: 'max_tokens');
    }
    if (host.contains('dashscope') || host.endsWith('.aliyuncs.com')) {
      return const OpenAiCompat(thinkingFormat: ThinkingFormat.qwen);
    }
    return const OpenAiCompat();
  }

  static String _normalizedHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.host.isNotEmpty) {
      return parsed.host.toLowerCase();
    }
    final withScheme = Uri.tryParse('https://$trimmed');
    return withScheme?.host.toLowerCase() ?? '';
  }

  /// 以 [sniff] 结果为底、profile 覆盖优先解析最终 compat。
  static OpenAiCompat resolve(String baseUrl, OpenAiCompat? overrides) {
    final detected = sniff(baseUrl);
    if (overrides == null) {
      return detected;
    }
    return OpenAiCompat(
      maxTokensField: overrides.maxTokensField,
      supportsDeveloperRole: overrides.supportsDeveloperRole,
      thinkingFormat: overrides.thinkingFormat,
      supportsStreamIncludeUsage: overrides.supportsStreamIncludeUsage,
      supportsReasoningEffortNone: overrides.supportsReasoningEffortNone,
    );
  }

  factory OpenAiCompat.fromJson(Map<String, dynamic> json) =>
      _$OpenAiCompatFromJson(json);

  Map<String, dynamic> toJson() => _$OpenAiCompatToJson(this);
}
