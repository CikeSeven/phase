import 'dart:collection';
import 'dart:convert';

import 'model_cost.dart';
import 'reasoning_effort.dart';

/// models.dev 目录的本地瘦身表示：承载 `limit.context` / `limit.output`、
/// `cost` 单价、`reasoning_options` 推理等级范围与 `modalities.input` 输入多模态元数据，
/// 用于上下文窗口、输出预留、参考费用估算、推理等级范围与音视频/图片能力自动匹配。
/// 数据来自社区维护的 models.dev，准确性以服务商实际行为为准；用户手填值始终优先。
int? _positiveInt(Object? value) {
  if (value is! num || !value.isFinite || value <= 0) return null;
  final parsed = value.toInt();
  return parsed > 0 ? parsed : null;
}

/// models.dev 目录声明的输入多模态支持（图片 / 音频 / 视频）。
class ModelInputModalities {
  const ModelInputModalities({
    required this.image,
    required this.audio,
    required this.video,
  });

  final bool image;
  final bool audio;
  final bool video;

  int toBitmask() => (image ? 1 : 0) | (audio ? 2 : 0) | (video ? 4 : 0);

  static ModelInputModalities? tryFromBitmask(Object? raw) {
    if (raw is! int || raw < 0 || raw > 7) return null;
    return ModelInputModalities(
      image: (raw & 1) != 0,
      audio: (raw & 2) != 0,
      video: (raw & 4) != 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ModelInputModalities &&
      other.image == image &&
      other.audio == audio &&
      other.video == video;

  @override
  int get hashCode => Object.hash(image, audio, video);
}

/// 解析 models.dev 单个模型对象的 `modalities.input`（缺失或无有效字符串时返回 null）。
ModelInputModalities? parseModelsDevInputModalities(Map<Object?, Object?> raw) {
  final modalities = raw['modalities'];
  if (modalities is! Map) return null;
  final input = modalities['input'];
  if (input is! List || input.isEmpty) return null;
  var image = false;
  var audio = false;
  var video = false;
  var hasValidItem = false;
  for (final item in input) {
    if (item is! String) continue;
    final normalized = item.trim().toLowerCase();
    if (normalized.isEmpty) continue;
    hasValidItem = true;
    switch (normalized) {
      case 'image':
        image = true;
      case 'audio':
        audio = true;
      case 'video':
        video = true;
    }
  }
  if (!hasValidItem) return null;
  return ModelInputModalities(image: image, audio: audio, video: video);
}

/// 单个模型的目录上限、单价、推理范围与输入多模态；字段为空表示 models.dev 未提供该项。
///
/// [reasoningEfforts] 语义：
/// - `null`：目录未声明具体推理范围（如未提供 `reasoning_options`）；
/// - `const []`：目录明确 `reasoning: false`（非推理模型）；
/// - 非空列表：目录声明的可选推理等级（已按 [ReasoningEffort.values] 升序去重）。
class ModelCatalogEntry {
  const ModelCatalogEntry({
    this.contextWindow,
    this.maxOutputTokens,
    this.cost,
    this.reasoningEfforts,
    this.inputModalities,
  });

  final int? contextWindow;
  final int? maxOutputTokens;
  final ModelCostSpec? cost;
  final List<ReasoningEffort>? reasoningEfforts;
  final ModelInputModalities? inputModalities;

  bool get isEmpty =>
      contextWindow == null &&
      maxOutputTokens == null &&
      cost == null &&
      reasoningEfforts == null &&
      inputModalities == null;

  Map<String, dynamic> toJson() => {
    if (contextWindow != null) 'c': contextWindow,
    if (maxOutputTokens != null) 'o': maxOutputTokens,
    if (cost != null) 'p': cost!.toJson(),
    if (reasoningEfforts != null)
      'r': encodeReasoningEffortsMask(reasoningEfforts!),
    if (inputModalities != null) 'm': inputModalities!.toBitmask(),
  };

  factory ModelCatalogEntry.fromJson(Map<String, dynamic> json) =>
      ModelCatalogEntry(
        contextWindow: _positiveInt(json['c']),
        maxOutputTokens: _positiveInt(json['o']),
        cost: ModelCostSpec.tryFromJson(json['p']),
        reasoningEfforts: decodeReasoningEffortsMask(json['r']),
        inputModalities: ModelInputModalities.tryFromBitmask(json['m']),
      );
}

/// 将 models.dev 单个模型对象的 `reasoning` / `reasoning_options` 解析为推理等级范围。
///
/// 规则：
/// - `reasoning == false` → `const []`（明确不支持推理）；
/// - `reasoning_options` 含 `effort` → 映射其枚举值（`none`→`off`、`minimal`→`low`），
///   若同时存在 `toggle` 或 `budget_tokens.min == 0` 则补充 `off`；
/// - 无 `effort` 但含 `budget_tokens` → 含 `low..max`，若同时存在 `toggle` 或 `min == 0` 则含 `off`；
/// - 仅含 `toggle` → 开关两档 `[off, medium]`（兼容 qwen 等将 low 视为关闭的协议）；
/// - 其余（`reasoning: true` 且 `reasoning_options` 为空/缺失）→ `null`（交由本地默认全档）。
List<ReasoningEffort>? parseModelsDevReasoningEfforts(
  Map<Object?, Object?> raw,
) {
  final reasoning = raw['reasoning'];
  if (reasoning == false) return const [];
  final options = raw['reasoning_options'];
  if (options is! List || options.isEmpty) return null;

  var hasToggle = false;
  var hasBudget = false;
  var budgetAllowsZero = false;
  var hasEffortOption = false;
  final efforts = <ReasoningEffort>{};

  for (final item in options) {
    if (item is! Map) continue;
    switch (item['type']) {
      case 'toggle':
        hasToggle = true;
      case 'budget_tokens':
        hasBudget = true;
        final min = item['min'];
        if (min is num && min == 0) {
          budgetAllowsZero = true;
        }
      case 'effort':
        hasEffortOption = true;
        final values = item['values'];
        if (values is List) {
          for (final entry in values) {
            if (entry is! String) continue;
            switch (entry.trim().toLowerCase()) {
              case 'none':
                efforts.add(ReasoningEffort.off);
              case 'minimal' || 'low':
                efforts.add(ReasoningEffort.low);
              case 'medium':
                efforts.add(ReasoningEffort.medium);
              case 'high':
                efforts.add(ReasoningEffort.high);
              case 'xhigh':
                efforts.add(ReasoningEffort.xhigh);
              case 'max':
                efforts.add(ReasoningEffort.max);
            }
          }
        }
    }
  }

  if (hasEffortOption && efforts.isNotEmpty) {
    if (hasToggle || budgetAllowsZero) {
      efforts.add(ReasoningEffort.off);
    }
    return normalizeReasoningEfforts(efforts);
  }
  if (hasBudget) {
    return normalizeReasoningEfforts([
      if (hasToggle || budgetAllowsZero) ReasoningEffort.off,
      ...ReasoningEffort.levels,
    ]);
  }
  if (hasToggle) {
    return const [ReasoningEffort.off, ReasoningEffort.medium];
  }
  return null;
}

/// 命中目录单价时的定位信息。
class ModelCatalogCostMatch {
  const ModelCatalogCostMatch({
    required this.providerId,
    required this.modelId,
    required this.cost,
  });

  final String providerId;
  final String modelId;
  final ModelCostSpec cost;
}

/// 生效上下文窗口的来源。
enum ContextWindowSource { user, catalog, localDefault }

/// 输出预留的来源：协议请求实际参数 / 目录上限 / 本地保守预留。
enum OutputReserveSource { protocol, catalog, localDefault }

typedef _Candidate = ({
  String providerId,
  String modelId,
  ModelCatalogEntry entry,
});
typedef _SegmentIndex = Map<String, List<_Candidate>>;

String _lastSegment(String id) => id.substring(id.lastIndexOf('/') + 1);

_SegmentIndex _indexBySegment(
  Map<String, Map<String, ModelCatalogEntry>> providers,
) {
  final index = <String, List<_Candidate>>{};
  providers.forEach((providerId, models) {
    models.forEach((modelId, entry) {
      (index[_lastSegment(modelId)] ??= []).add((
        providerId: providerId,
        modelId: modelId,
        entry: entry,
      ));
    });
  });
  return index;
}

/// 按 models.dev providerId 组织的瘦身目录。
class ModelCatalog {
  /// 手动构造的目录也视为只读快照，更新时替换整个实例。
  const ModelCatalog({required this.providers, this.fetchedAt}) : _index = null;

  // 在解析快照的 isolate 内建好索引，首行绘制无需承担一次全量扫描。
  ModelCatalog._snapshot(
    Map<String, Map<String, ModelCatalogEntry>> source,
    this.fetchedAt,
  ) : providers = UnmodifiableMapView(source),
      _index = _indexBySegment(source);

  final _SegmentIndex? _index;

  // 保留 const 构造能力。手动构造时按需建立，旧快照释放时同时释放索引。
  static final _manualIndexes = Expando<_SegmentIndex>();

  /// models.dev providerId → modelId → 上限。
  final Map<String, Map<String, ModelCatalogEntry>> providers;

  /// 拉取时间；null 表示打包进来的内置快照。
  final DateTime? fetchedAt;

  static const empty = ModelCatalog(providers: {});

  /// 未编目模型的本地默认窗口；偏乐观，用户可通过手填修正。
  static const localDefaultWindow = 128000;

  /// 输出上限未知时的本地保守预留。
  static const localDefaultOutputReserve = 4096;

  /// 同名候选并列时优先已选预设的目录；不限制模型的全局匹配范围。
  static const presetToModelsDev = <String, String>{
    'openai': 'openai',
    'anthropic': 'anthropic',
    'google': 'google',
    'deepseek': 'deepseek',
    'moonshot': 'moonshotai',
    'moonshot-intl': 'moonshotai',
    'zhipu': 'zhipuai',
    'zai': 'zai',
    'qwen': 'alibaba',
    'siliconflow': 'siliconflow',
    'minimax': 'minimax',
    'minimax-cn': 'minimax-cn',
    'opencode': 'opencode',
    'opencode-go': 'opencode-go',
    'openrouter': 'openrouter',
    'groq': 'groq',
    'xai': 'xai',
    'mistral': 'mistral',
    'cerebras': 'cerebras',
    'together': 'togetherai',
    'fireworks': 'fireworks-ai',
    'nvidia': 'nvidia',
    'huggingface': 'huggingface',
    'baseten': 'baseten',
    'vercel-ai-gateway': 'vercel',
  };

  /// 一方模型原厂目录标识：跨服务商回退（如 custom 或代理）时优先于第三方聚合商，
  /// 避免按字母序落入 302ai / abacus 等缺失多模态或推理元数据的转售条目。
  static const _authoritativeProviders = <String>{
    'openai',
    'anthropic',
    'google',
    'deepseek',
    'xai',
    'mistral',
    'alibaba',
    'moonshotai',
    'zhipuai',
    'zai',
    'minimax',
    'minimax-cn',
    'cohere',
    'nvidia',
    'xiaomi',
  };

  // 版本 5 新增 inputModalities（m 位掩码）元数据，不复用旧版缓存与 ETag。
  static const _envelopeVersion = 5;

  int get modelCount =>
      providers.values.fold(0, (sum, models) => sum + models.length);

  /// 按模型名跨服务商查找，包括 custom / ollama 配置。
  /// 精确 id 优先于命名空间末段互配；同级优先已选预设，再按模型 id、
  /// 服务商 id 排序，避免目录返回顺序影响预算。不改写请求中的模型 id。
  ModelCatalogEntry? lookup(String presetId, String modelId) {
    return _match(presetId, modelId)?.entry;
  }

  /// 查找目录声明的推理等级范围（非空）；预设服务商未收录具体选项时跨目录按同名回退。
  List<ReasoningEffort>? lookupReasoningEfforts(
    String presetId,
    String modelId,
  ) {
    return _match(
      presetId,
      modelId,
      requireReasoningEfforts: true,
    )?.entry.reasoningEfforts;
  }

  /// 查找目录是否明确声明该模型支持推理；未知时返回 null。
  bool? lookupSupportsReasoning(String presetId, String modelId) {
    final efforts = _match(
      presetId,
      modelId,
      requireReasoningFlag: true,
    )?.entry.reasoningEfforts;
    if (efforts == null) return null;
    return efforts.isNotEmpty;
  }

  /// 查找目录声明的输入多模态能力（图片 / 音频 / 视频）；预设服务商未声明时跨目录按同名回退。
  ModelInputModalities? lookupInputModalities(String presetId, String modelId) {
    return _match(
      presetId,
      modelId,
      requireInputModalities: true,
    )?.entry.inputModalities;
  }

  /// 查找可用于费用估算的目录单价：优先 `responseModelId`，其次 `requestedModelId`。
  /// 仅在包含有效 `cost` 的条目里按与 [lookup] 一致的确定性顺序排序。
  ModelCatalogCostMatch? lookupCostMatch({
    required String presetId,
    required String requestedModelId,
    String? responseModelId,
  }) {
    if (responseModelId != null && responseModelId.trim().isNotEmpty) {
      final hit = _match(presetId, responseModelId, requireCost: true);
      if (hit != null) {
        return ModelCatalogCostMatch(
          providerId: hit.providerId,
          modelId: hit.modelId,
          cost: hit.entry.cost!,
        );
      }
    }
    final hit = _match(presetId, requestedModelId, requireCost: true);
    if (hit == null) return null;
    return ModelCatalogCostMatch(
      providerId: hit.providerId,
      modelId: hit.modelId,
      cost: hit.entry.cost!,
    );
  }

  _Candidate? _match(
    String presetId,
    String modelId, {
    bool requireCost = false,
    bool requireReasoningEfforts = false,
    bool requireReasoningFlag = false,
    bool requireInputModalities = false,
  }) {
    final id = modelId.trim();
    final segment = _lastSegment(id);
    if (segment.isEmpty) return null;
    final index =
        _index ?? (_manualIndexes[this] ??= _indexBySegment(providers));
    final candidates = index[segment];
    if (candidates == null) return null;

    // 完整 ID 命中也必定在同一末段中。按需过滤缺项后再按原确定性规则择优：
    // 精确 ID 优先于末段匹配；同级按「已选预设 > 原厂目录 > 第三方聚合商」择优。
    final preferredProvider = presetToModelsDev[presetId];
    _Candidate? best;
    var bestRank = 6;
    for (final candidate in candidates) {
      if (requireCost && candidate.entry.cost == null) continue;
      if (requireReasoningEfforts &&
          (candidate.entry.reasoningEfforts == null ||
              candidate.entry.reasoningEfforts!.isEmpty)) {
        continue;
      }
      if (requireReasoningFlag && candidate.entry.reasoningEfforts == null) {
        continue;
      }
      if (requireInputModalities && candidate.entry.inputModalities == null) {
        continue;
      }
      final providerTier = candidate.providerId == preferredProvider
          ? 0
          : (_authoritativeProviders.contains(candidate.providerId) ? 1 : 2);
      final rank = (candidate.modelId == id ? 0 : 3) + providerTier;
      if (rank == 0) return candidate;
      if (rank > bestRank) continue;
      if (rank == bestRank && best != null) {
        final order = candidate.modelId.compareTo(best.modelId);
        if (order > 0 ||
            (order == 0 &&
                candidate.providerId.compareTo(best.providerId) >= 0)) {
          continue;
        }
      }
      best = candidate;
      bestRank = rank;
    }
    return best;
  }

  /// 完整的 models.dev api.json → 瘦身目录；保留所有服务商的有效模型上限与单价。
  /// 生成脚本与运行期刷新共用，避免两套精简逻辑。
  static ModelCatalog slimFromModelsDevJson(
    Map<String, dynamic> apiJson, {
    DateTime? fetchedAt,
  }) {
    final providers = <String, Map<String, ModelCatalogEntry>>{};
    for (final MapEntry(key: providerId, value: raw) in apiJson.entries) {
      if (raw is! Map) continue;
      final models = raw['models'];
      if (models is! Map) continue;
      final slimmed = <String, ModelCatalogEntry>{};
      for (final MapEntry(:key, :value) in models.entries) {
        if (key is! String || value is! Map) continue;
        final limit = value['limit'];
        final entry = ModelCatalogEntry(
          contextWindow: limit is Map ? _positiveInt(limit['context']) : null,
          maxOutputTokens: limit is Map ? _positiveInt(limit['output']) : null,
          cost: ModelCostSpec.fromModelsDevJson(value['cost']),
          reasoningEfforts: parseModelsDevReasoningEfforts(value),
          inputModalities: parseModelsDevInputModalities(value),
        );
        if (!entry.isEmpty) slimmed[key] = entry;
      }
      if (slimmed.isNotEmpty) {
        providers[providerId] = UnmodifiableMapView(slimmed);
      }
    }
    return ModelCatalog._snapshot(providers, fetchedAt);
  }

  Map<String, dynamic> toJson() => {
    'v': _envelopeVersion,
    if (fetchedAt != null) 'fetchedAt': fetchedAt!.toIso8601String(),
    'providers': {
      for (final MapEntry(:key, :value) in providers.entries)
        key: {
          for (final MapEntry(key: modelId, value: entry) in value.entries)
            modelId: entry.toJson(),
        },
    },
  };

  /// 解析内置快照或缓存文件；任何损坏都返回 null，由调用方决定回退。
  static ModelCatalog? tryParse(String jsonText) =>
      tryParseEnvelope(jsonText)?.catalog;

  /// 目录和 ETag 共用一次 JSON 解码，避免读取缓存时重复解析整份快照。
  static ({ModelCatalog catalog, String? etag})? tryParseEnvelope(
    String jsonText,
  ) {
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['v'] != _envelopeVersion) return null;
      final rawProviders = decoded['providers'];
      if (rawProviders is! Map) return null;
      final providers = <String, Map<String, ModelCatalogEntry>>{};
      for (final MapEntry(:key, :value) in rawProviders.entries) {
        if (key is! String || value is! Map) return null;
        final models = <String, ModelCatalogEntry>{};
        for (final MapEntry(key: modelId, value: entry) in value.entries) {
          if (modelId is! String || entry is! Map<String, dynamic>) {
            return null;
          }
          final limits = ModelCatalogEntry.fromJson(entry);
          if (!limits.isEmpty) models[modelId] = limits;
        }
        if (models.isNotEmpty) providers[key] = UnmodifiableMapView(models);
      }
      if (providers.isEmpty) return null;
      final fetchedAtText = decoded['fetchedAt'];
      final fetchedAt = fetchedAtText is String
          ? DateTime.tryParse(fetchedAtText)
          : null;
      if (fetchedAtText != null && fetchedAt == null) return null;
      final etag = decoded['etag'];
      return (
        catalog: ModelCatalog._snapshot(providers, fetchedAt),
        etag: etag is String ? etag : null,
      );
    } on Object {
      // 快照/缓存损坏时静默回退，不阻塞启动。
      return null;
    }
  }
}

/// 解析 RunConfiguration 快照里可空的来源名；老快照无来源字段时
/// 按窗口是否手填推断（非空→user，空→localDefault）。
ContextWindowSource windowSourceFromSnapshot(
  String? name, {
  required int? contextWindow,
}) {
  if (name != null) {
    final parsed = ContextWindowSource.values.asNameMap()[name];
    if (parsed != null) return parsed;
  }
  return contextWindow != null
      ? ContextWindowSource.user
      : ContextWindowSource.localDefault;
}

/// 一次解析的结果：窗口永不为 null；目录输出上限仅在用户未设置时出现。
class ResolvedContextLimits {
  const ResolvedContextLimits({
    required this.contextWindow,
    required this.source,
    this.catalogMaxOutputTokens,
  });

  final int contextWindow;
  final ContextWindowSource source;

  /// 只用于本地输出预留，绝不下发为请求参数。
  final int? catalogMaxOutputTokens;
}

/// 目录 `limit.output` 等于或超过上下文窗口（如 models.dev 中 1M/1M 条目）时，
/// 不能直接作为强制输出预留，否则会把可用输入预算压成非正数导致首轮即失败；
/// 仅对目录估算值执行此护栏，用户或协议显式参数仍按原样严格校验。
int? usableCatalogOutputReserve({
  required int windowTokens,
  required int? catalogMaxOutputTokens,
  int marginTokens = 1024,
}) {
  if (catalogMaxOutputTokens == null || catalogMaxOutputTokens <= 0) {
    return null;
  }
  return windowTokens - catalogMaxOutputTokens - marginTokens > 0
      ? catalogMaxOutputTokens
      : null;
}

/// 解析优先级：用户手填 > models.dev 目录 > 本地默认 128000。
ResolvedContextLimits resolveContextLimits({
  required String presetId,
  required String modelId,
  required int? userContextWindow,
  required int? userMaxOutputTokens,
  required ModelCatalog catalog,
}) {
  if (userContextWindow != null) {
    return ResolvedContextLimits(
      contextWindow: userContextWindow,
      source: ContextWindowSource.user,
      catalogMaxOutputTokens: userMaxOutputTokens == null
          ? catalog.lookup(presetId, modelId)?.maxOutputTokens
          : null,
    );
  }
  final entry = catalog.lookup(presetId, modelId);
  if (entry?.contextWindow != null) {
    return ResolvedContextLimits(
      contextWindow: entry!.contextWindow!,
      source: ContextWindowSource.catalog,
      catalogMaxOutputTokens: userMaxOutputTokens == null
          ? entry.maxOutputTokens
          : null,
    );
  }
  return ResolvedContextLimits(
    contextWindow: ModelCatalog.localDefaultWindow,
    source: ContextWindowSource.localDefault,
    catalogMaxOutputTokens: userMaxOutputTokens == null
        ? entry?.maxOutputTokens
        : null,
  );
}

/// 解析优先级：用户自定义 > models.dev 目录 > 本地统一默认（全部档位）。
List<ReasoningEffort> resolveCatalogReasoningEfforts({
  required String presetId,
  required String modelId,
  required bool supportsReasoning,
  required List<ReasoningEffort>? userReasoningEfforts,
  required ModelCatalog? catalog,
}) => resolveSupportedReasoningEfforts(
  supportsReasoning: supportsReasoning,
  configuredEfforts: userReasoningEfforts,
  catalogEfforts: catalog?.lookupReasoningEfforts(presetId, modelId),
);
