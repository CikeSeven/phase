import 'api_protocol.dart';
import 'web_search_result.dart';

/// 供应商级原生搜索策略。
///
/// [auto] 按当前协议与已知服务商（presetId / baseUrl）自动匹配；
/// 其余枚举允许用户针对任意中转站或兼容网关显式指定原生搜索方式。
enum NativeSearchStrategy {
  /// 自动匹配当前协议与已知服务商。
  auto,

  /// OpenAI Responses / Codex 托管原生搜索（`tools: [{"type": "web_search", ...}]`）。
  openaiResponses,

  /// Codex 独立搜索端点（`POST {baseUrl}/alpha/search`，复用当前供应商凭据）。
  codexStandaloneSearch,

  /// Anthropic / DeepSeek Messages 服务端搜索工具（`web_search_20250305`）。
  anthropicWebSearch,

  /// Google Gemini 原生 Google Search Grounding（`tools: [{"google_search": {}}]`）。
  googleSearch,

  /// DeepSeek Search API 直连（`POST {origin}/v1/tools/search`，复用当前供应商凭据，零额外模型 token）。
  deepseekSearchApi,

  /// OpenAI Chat Completions 搜索参数（`web_search_options`）。
  openaiChatWebSearch,

  /// OpenRouter 联网插件（`plugins: [{"id": "web", ...}]`）。
  openRouterWeb,

  /// 阿里云百炼 / Qwen 原生搜索（`enable_search: true` + `search_options`）。
  qwenEnableSearch,

  /// 智谱 GLM / Z.AI 原生搜索（`tools: [{"type": "web_search", ...}]`）。
  zhipuWebSearch,

  /// Moonshot / Kimi 内置搜索函数（`builtin_function`: `$web_search`）。
  moonshotBuiltinSearch,

  /// xAI Grok 原生搜索（Responses `web_search` / Completions `search_parameters`）。
  xaiLiveSearch,

  /// 火山方舟 / 豆包搜索（Responses `web_search` / Completions `web_search_options`）。
  volcengineWebSearch,

  /// 服务端默认自带联网（如 Perplexity Sonar；不额外注入参数，仅替换内置搜索并解析来源引用）。
  providerBuiltin;

  static NativeSearchStrategy fromName(String? name) {
    return NativeSearchStrategy.values.asNameMap()[name] ??
        NativeSearchStrategy.auto;
  }

  /// 是否通过当前供应商自己的独立 HTTP 搜索接口执行（保留 `web_search` 工具名但替换后端）。
  bool get usesProviderDirectApi =>
      this == deepseekSearchApi || this == codexStandaloneSearch;

  /// 是否使用客户端原样回传的内置函数调用（Moonshot `$web_search`）。
  bool get usesClientPassthroughTool => this == moonshotBuiltinSearch;

  /// 是否由服务端在主对话轮次内透明执行搜索（直接移除客户端 `web_search` 工具）。
  bool get isInTurnServerSearch =>
      this != auto && !usesProviderDirectApi && !usesClientPassthroughTool;

  String get shortLabel => switch (this) {
    auto => '自动',
    openaiResponses => 'Codex / Responses',
    codexStandaloneSearch => 'Codex Search API',
    anthropicWebSearch => 'Anthropic / DeepSeek',
    googleSearch => 'Google Search',
    deepseekSearchApi => 'DeepSeek Search API',
    openaiChatWebSearch => 'OpenAI Chat',
    openRouterWeb => 'OpenRouter',
    qwenEnableSearch => '阿里云百炼',
    zhipuWebSearch => '智谱 GLM',
    moonshotBuiltinSearch => 'Moonshot Kimi',
    xaiLiveSearch => 'xAI Grok',
    volcengineWebSearch => '火山方舟',
    providerBuiltin => '服务端自带联网',
  };

  String get optionLabel => switch (this) {
    auto => '自动匹配',
    openaiResponses => 'OpenAI Responses / Codex（web_search）',
    codexStandaloneSearch => 'Codex 独立搜索端点（alpha/search）',
    anthropicWebSearch => 'Anthropic / DeepSeek Messages（web_search_20250305）',
    googleSearch => 'Google Gemini（google_search）',
    deepseekSearchApi => 'DeepSeek Search API（/v1/tools/search）',
    openaiChatWebSearch => 'OpenAI Chat（web_search_options）',
    openRouterWeb => 'OpenRouter（plugins: web）',
    qwenEnableSearch => '阿里云百炼 / Qwen（enable_search）',
    zhipuWebSearch => '智谱 GLM / Z.AI（web_search）',
    moonshotBuiltinSearch => 'Moonshot / Kimi（\$web_search）',
    xaiLiveSearch => 'xAI Grok 搜索',
    volcengineWebSearch => '火山方舟 / 豆包搜索',
    providerBuiltin => '服务端自带联网（如 Perplexity）',
  };
}

/// Codex / OpenAI Responses 托管搜索的网络访问模式。
enum NativeSearchAccessMode {
  /// 实时联网搜索（`external_web_access: true`，Codex 默认 live 模式）。
  live,

  /// 缓存索引搜索（`external_web_access: false`，Codex cached 模式）。
  cached,

  /// 仅抓取已索引页面（`external_web_access: true, indexed_web_access: true`）。
  indexed,

  /// 精简兼容（仅下发 `{"type": "web_search"}`，不附带 `external_web_access`）。
  minimal;

  static NativeSearchAccessMode fromName(String? name) {
    return NativeSearchAccessMode.values.asNameMap()[name] ??
        NativeSearchAccessMode.live;
  }

  String get label => switch (this) {
    live => '实时联网（Live）',
    cached => '缓存索引（Cached）',
    indexed => '索引抓取（Indexed）',
    minimal => '精简兼容（仅 type）',
  };
}

/// OpenAI Responses / Chat `search_context_size` 档位。
enum NativeSearchContextSize {
  unspecified,
  low,
  medium,
  high;

  static NativeSearchContextSize fromName(String? name) {
    return NativeSearchContextSize.values.asNameMap()[name] ??
        NativeSearchContextSize.unspecified;
  }

  String get label => switch (this) {
    unspecified => '默认（不下发）',
    low => '低（low）',
    medium => '中（medium）',
    high => '高（high）',
  };
}

/// 阿里云百炼 / Qwen `search_options.search_strategy` 档位。
enum QwenSearchStrategy {
  unspecified,
  turbo,
  max,
  agent;

  static QwenSearchStrategy fromName(String? name) {
    return QwenSearchStrategy.values.asNameMap()[name] ??
        QwenSearchStrategy.unspecified;
  }

  String get label => switch (this) {
    unspecified => '默认（不下发）',
    turbo => '快速（turbo）',
    max => '全面（max）',
    agent => '代理检索（agent）',
  };
}

/// 服务商级原生搜索配置（非敏感，随 `ProviderGatewayConfig` 持久化并冻结至运行快照）。
class ProviderNativeSearchConfig {
  const ProviderNativeSearchConfig({
    this.enabled = false,
    this.strategy = NativeSearchStrategy.auto,
    this.accessMode = NativeSearchAccessMode.live,
    this.contextSize = NativeSearchContextSize.unspecified,
    this.maxUses = 5,
    this.includeXSearch = false,
    this.qwenStrategy = QwenSearchStrategy.unspecified,
  });

  final bool enabled;
  final NativeSearchStrategy strategy;
  final NativeSearchAccessMode accessMode;
  final NativeSearchContextSize contextSize;
  final int maxUses;
  final bool includeXSearch;
  final QwenSearchStrategy qwenStrategy;

  bool get isDefault =>
      !enabled &&
      strategy == NativeSearchStrategy.auto &&
      accessMode == NativeSearchAccessMode.live &&
      contextSize == NativeSearchContextSize.unspecified &&
      maxUses == 5 &&
      !includeXSearch &&
      qwenStrategy == QwenSearchStrategy.unspecified;

  ProviderNativeSearchConfig copyWith({
    bool? enabled,
    NativeSearchStrategy? strategy,
    NativeSearchAccessMode? accessMode,
    NativeSearchContextSize? contextSize,
    int? maxUses,
    bool? includeXSearch,
    QwenSearchStrategy? qwenStrategy,
  }) => ProviderNativeSearchConfig(
    enabled: enabled ?? this.enabled,
    strategy: strategy ?? this.strategy,
    accessMode: accessMode ?? this.accessMode,
    contextSize: contextSize ?? this.contextSize,
    maxUses: (maxUses ?? this.maxUses).clamp(1, 20),
    includeXSearch: includeXSearch ?? this.includeXSearch,
    qwenStrategy: qwenStrategy ?? this.qwenStrategy,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    if (strategy != NativeSearchStrategy.auto) 'strategy': strategy.name,
    if (accessMode != NativeSearchAccessMode.live)
      'accessMode': accessMode.name,
    if (contextSize != NativeSearchContextSize.unspecified)
      'contextSize': contextSize.name,
    if (maxUses != 5) 'maxUses': maxUses,
    if (includeXSearch) 'includeXSearch': true,
    if (qwenStrategy != QwenSearchStrategy.unspecified)
      'qwenStrategy': qwenStrategy.name,
  };

  factory ProviderNativeSearchConfig.fromJson(Map<String, dynamic> json) {
    final rawMax = json['maxUses'];
    final maxUses = rawMax is int ? rawMax.clamp(1, 20) : 5;
    return ProviderNativeSearchConfig(
      enabled: json['enabled'] as bool? ?? false,
      strategy: NativeSearchStrategy.fromName(json['strategy'] as String?),
      accessMode: NativeSearchAccessMode.fromName(
        json['accessMode'] as String?,
      ),
      contextSize: NativeSearchContextSize.fromName(
        json['contextSize'] as String?,
      ),
      maxUses: maxUses,
      includeXSearch: json['includeXSearch'] as bool? ?? false,
      qwenStrategy: QwenSearchStrategy.fromName(
        json['qwenStrategy'] as String?,
      ),
    );
  }
}

/// 已解析为具体策略的原生搜索运行配置（[strategy] 永不为 `auto`）。
class ResolvedNativeSearch {
  const ResolvedNativeSearch({
    required this.strategy,
    this.accessMode = NativeSearchAccessMode.live,
    this.contextSize = NativeSearchContextSize.unspecified,
    this.maxUses = 5,
    this.includeXSearch = false,
    this.qwenStrategy = QwenSearchStrategy.unspecified,
  });

  final NativeSearchStrategy strategy;
  final NativeSearchAccessMode accessMode;
  final NativeSearchContextSize contextSize;
  final int maxUses;
  final bool includeXSearch;
  final QwenSearchStrategy qwenStrategy;

  bool get usesProviderDirectApi => strategy.usesProviderDirectApi;
  bool get usesClientPassthroughTool => strategy.usesClientPassthroughTool;
  bool get isInTurnServerSearch => strategy.isInTurnServerSearch;
}

/// 返回指定 [ApiProtocol] 下合法可选的原生搜索策略列表（始终以 [NativeSearchStrategy.auto] 开头）。
List<NativeSearchStrategy> supportedNativeSearchStrategies(
  ApiProtocol protocol,
) => switch (protocol) {
  ApiProtocol.openaiResponses => const [
    NativeSearchStrategy.auto,
    NativeSearchStrategy.openaiResponses,
    NativeSearchStrategy.codexStandaloneSearch,
    NativeSearchStrategy.xaiLiveSearch,
    NativeSearchStrategy.volcengineWebSearch,
    NativeSearchStrategy.deepseekSearchApi,
    NativeSearchStrategy.providerBuiltin,
  ],
  ApiProtocol.anthropicMessages => const [
    NativeSearchStrategy.auto,
    NativeSearchStrategy.anthropicWebSearch,
    NativeSearchStrategy.deepseekSearchApi,
    NativeSearchStrategy.providerBuiltin,
  ],
  ApiProtocol.googleGenerativeAi => const [
    NativeSearchStrategy.auto,
    NativeSearchStrategy.googleSearch,
    NativeSearchStrategy.providerBuiltin,
  ],
  ApiProtocol.openaiCompletions => const [
    NativeSearchStrategy.auto,
    NativeSearchStrategy.deepseekSearchApi,
    NativeSearchStrategy.openRouterWeb,
    NativeSearchStrategy.qwenEnableSearch,
    NativeSearchStrategy.zhipuWebSearch,
    NativeSearchStrategy.moonshotBuiltinSearch,
    NativeSearchStrategy.openaiChatWebSearch,
    NativeSearchStrategy.xaiLiveSearch,
    NativeSearchStrategy.volcengineWebSearch,
    NativeSearchStrategy.codexStandaloneSearch,
    NativeSearchStrategy.providerBuiltin,
  ],
};

/// 按协议、预设与 Base URL 推断默认原生搜索策略；未知 OpenAI 兼容网关返回 null 以避免盲猜报错。
NativeSearchStrategy? inferNativeSearchStrategy({
  required ApiProtocol protocol,
  required String presetId,
  required String baseUrl,
}) {
  final lowerUrl = baseUrl.toLowerCase();
  final host = Uri.tryParse(baseUrl)?.host.toLowerCase() ?? '';
  switch (protocol) {
    case ApiProtocol.openaiResponses:
      if (presetId == 'xai' || host.contains('api.x.ai')) {
        return NativeSearchStrategy.xaiLiveSearch;
      }
      if (host.contains('volces.com') || lowerUrl.contains('ark.cn-')) {
        return NativeSearchStrategy.volcengineWebSearch;
      }
      return NativeSearchStrategy.openaiResponses;
    case ApiProtocol.anthropicMessages:
      return NativeSearchStrategy.anthropicWebSearch;
    case ApiProtocol.googleGenerativeAi:
      return NativeSearchStrategy.googleSearch;
    case ApiProtocol.openaiCompletions:
      if (presetId == 'deepseek' || host.contains('deepseek.com')) {
        return NativeSearchStrategy.deepseekSearchApi;
      }
      if (presetId == 'openrouter' || host.contains('openrouter.ai')) {
        return NativeSearchStrategy.openRouterWeb;
      }
      if (presetId == 'qwen' ||
          host.contains('dashscope') ||
          host.contains('aliyuncs.com')) {
        return NativeSearchStrategy.qwenEnableSearch;
      }
      if (presetId == 'zhipu' ||
          presetId == 'zai' ||
          host.contains('bigmodel.cn') ||
          host.contains('api.z.ai')) {
        return NativeSearchStrategy.zhipuWebSearch;
      }
      if (presetId == 'moonshot' ||
          presetId == 'moonshot-intl' ||
          host.contains('moonshot.cn') ||
          host.contains('moonshot.ai')) {
        return NativeSearchStrategy.moonshotBuiltinSearch;
      }
      if (presetId == 'xai' || host.contains('api.x.ai')) {
        return NativeSearchStrategy.xaiLiveSearch;
      }
      if (host.contains('perplexity.ai')) {
        return NativeSearchStrategy.providerBuiltin;
      }
      if (host.contains('volces.com') || lowerUrl.contains('ark.cn-')) {
        return NativeSearchStrategy.volcengineWebSearch;
      }
      if (presetId == 'openai' || host.contains('api.openai.com')) {
        return NativeSearchStrategy.openaiChatWebSearch;
      }
      return null;
  }
}

/// 解析本次对话最终生效的原生搜索配置；关闭或策略无法匹配当前协议时返回 null。
ResolvedNativeSearch? resolveNativeSearch({
  required ApiProtocol protocol,
  required String presetId,
  required String baseUrl,
  required ProviderNativeSearchConfig config,
}) {
  if (!config.enabled) return null;
  final supported = supportedNativeSearchStrategies(protocol);
  final effective = config.strategy == NativeSearchStrategy.auto
      ? inferNativeSearchStrategy(
          protocol: protocol,
          presetId: presetId,
          baseUrl: baseUrl,
        )
      : (supported.contains(config.strategy) ? config.strategy : null);
  if (effective == null || effective == NativeSearchStrategy.auto) return null;
  return ResolvedNativeSearch(
    strategy: effective,
    accessMode: config.accessMode,
    contextSize: config.contextSize,
    maxUses: config.maxUses,
    includeXSearch: config.includeXSearch,
    qwenStrategy: config.qwenStrategy,
  );
}

/// 服务端原生搜索块的结构化展示投影（由 `ProviderPart.data` 解析得到）。
class NativeWebSearchSnapshot {
  const NativeWebSearchSnapshot({
    required this.status,
    this.action = 'search',
    this.queries = const [],
    this.url,
    this.pattern,
    this.sources = const [],
    this.error,
  });

  /// `searching` | `completed` | `failed`
  final String status;

  /// `search` | `open_page` | `find_in_page`
  final String action;
  final List<String> queries;
  final String? url;
  final String? pattern;
  final List<WebSearchSource> sources;
  final String? error;

  bool get isSearching => status == 'searching';
  bool get isFailed => status == 'failed';

  String get titleLabel => switch (action) {
    'open_page' => '打开网页',
    'find_in_page' => '页内查找',
    _ => '原生搜索',
  };

  String get summaryTarget {
    if (action == 'open_page') return url ?? '';
    if (action == 'find_in_page') {
      if (pattern != null &&
          pattern!.isNotEmpty &&
          url != null &&
          url!.isNotEmpty) {
        return '“$pattern” · $url';
      }
      return pattern ?? url ?? '';
    }
    if (queries.isNotEmpty) return queries.join('；');
    if (sources.isNotEmpty) {
      final first = sources.first;
      return first.title?.isNotEmpty == true ? first.title! : first.url;
    }
    return '';
  }

  WebSearchResult toWebSearchResult(DateTime retrievedAt) => WebSearchResult(
    queries: queries,
    sources: sources,
    answers: const [],
    retrievedAt: retrievedAt,
    truncated: false,
  );

  static NativeWebSearchSnapshot? tryParse(Map<String, dynamic> data) {
    if (data['kind'] != 'native_web_search') return null;
    final rawQueries = data['queries'];
    final queries = <String>[
      if (rawQueries is List)
        for (final item in rawQueries)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final rawSources = data['sources'];
    final sources = <WebSearchSource>[];
    if (rawSources is List) {
      for (final item in rawSources) {
        if (item is! Map) continue;
        final url = item['url'];
        if (url is! String || url.trim().isEmpty) continue;
        sources.add(
          WebSearchSource(
            url: url.trim(),
            title:
                item['title'] is String &&
                    (item['title'] as String).trim().isNotEmpty
                ? (item['title'] as String).trim()
                : null,
            snippet:
                item['snippet'] is String &&
                    (item['snippet'] as String).trim().isNotEmpty
                ? (item['snippet'] as String).trim()
                : null,
            publishedAt:
                item['publishedAt'] is String &&
                    (item['publishedAt'] as String).trim().isNotEmpty
                ? (item['publishedAt'] as String).trim()
                : null,
          ),
        );
      }
    }
    final status = data['status'] is String
        ? data['status'] as String
        : 'completed';
    final action = data['action'] is String
        ? data['action'] as String
        : 'search';
    return NativeWebSearchSnapshot(
      status: status,
      action: action,
      queries: queries,
      url: data['url'] is String && (data['url'] as String).trim().isNotEmpty
          ? (data['url'] as String).trim()
          : null,
      pattern:
          data['pattern'] is String &&
              (data['pattern'] as String).trim().isNotEmpty
          ? (data['pattern'] as String).trim()
          : null,
      sources: sources,
      error:
          data['error'] is String && (data['error'] as String).trim().isNotEmpty
          ? (data['error'] as String).trim()
          : null,
    );
  }
}
