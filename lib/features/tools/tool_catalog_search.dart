import 'dart:convert';
import 'dart:math' as math;

import '../../data/models/tool_source.dart';

/// 工具目录条目：统一抽象内置低频工具与外部 MCP 工具，供 `mcp_search` 与 `tool_search` 共用。
class ToolCatalogEntry {
  ToolCatalogEntry({
    required this.sourceKind,
    required this.sourceId,
    required this.sourceName,
    required this.toolName,
    required this.description,
    required Map<String, dynamic> inputSchema,
    required this.definitionRevision,
    this.domain = '',
    this.activationMode = 'mcp_proxy',
    this.keywords = const [],
  }) : inputSchema = canonicalizeJsonMap(inputSchema);

  /// `'builtIn'` 或 `'mcp'`。
  final String sourceKind;
  final String sourceId;
  final String sourceName;

  /// 能力域（如 `'browser'`、`'android'`、`'mcp'`），便于按域筛选。
  final String domain;
  final String toolName;
  final String description;
  final Map<String, dynamic> inputSchema;
  final String definitionRevision;

  /// 调用路径提示：`'native'`（同轮激活原生工具）、`'mcp_proxy'`（经 `mcp_call`）、`'already_active'`。
  final String activationMode;
  final List<String> keywords;
}

/// 分页与超大 Schema 检索结果。
class ToolCatalogSearchResult {
  const ToolCatalogSearchResult({
    required this.totalMatches,
    required this.offset,
    required this.items,
    required this.hasMore,
    this.nextOffset,
    this.oversizedSingleEntry = false,
    this.errorCode,
    this.errorMessage,
  });

  final int totalMatches;
  final int offset;
  final List<Map<String, dynamic>> items;
  final bool hasMore;
  final int? nextOffset;
  final bool oversizedSingleEntry;
  final String? errorCode;
  final String? errorMessage;

  bool get isError => errorCode != null;
}

/// 统一工具目录检索与分页引擎（支持相关性排序、确定性 tie-breaker 与超大 Schema 受控展开）。
///
/// 职责边界：
/// - 纯内存检索与分页，不触发任何网络、进程或数据库副作用；
/// - 保证分页游标严格前进，绝不返回空页死循环或中途截断产生非法 JSON；
/// - 对超过 24 KiB / 64 KiB 或超出剩余上下文预算的单个 Schema 提供受控展开与明确降级错误。
abstract final class ToolCatalogSearchEngine {
  static const defaultLimit = 8;
  static const maxLimit = 20;
  static const softPageCapBytes = 24 * 1024;
  static const hardSingleEntryCapBytes = 64 * 1024;

  /// 目录工具单次 JSON 回执的硬上限（与 `toolResultText` 预览上限保持一致，确保完整分页与游标不被截断）。
  static const maxResultPayloadBytes = 80 * 1024;

  static ToolCatalogSearchResult search({
    required List<ToolCatalogEntry> entries,
    String query = '',
    String? exactTool,
    String? sourceFilter,
    String? domainFilter,
    int limit = defaultLimit,
    int offset = 0,
    bool includeSchema = false,
    String? propertyPath,
    int? remainingContextBudgetBytes,
    bool includeMcpAliases = true,
  }) {
    final normalizedLimit = limit.clamp(1, maxLimit);
    final normalizedOffset = math.max(0, offset);
    final normalizedExact = exactTool?.trim() ?? '';
    final normalizedQuery = query.trim().toLowerCase();
    final normalizedSource = sourceFilter?.trim().toLowerCase() ?? '';
    final normalizedDomain = domainFilter?.trim().toLowerCase() ?? '';
    final normalizedProperty = propertyPath?.trim() ?? '';
    final terms = normalizedQuery
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList();

    final scored = <({ToolCatalogEntry entry, int tier})>[];
    for (final entry in entries) {
      if (normalizedSource.isNotEmpty &&
          entry.sourceId.toLowerCase() != normalizedSource &&
          entry.sourceName.toLowerCase() != normalizedSource) {
        continue;
      }
      if (normalizedDomain.isNotEmpty &&
          entry.domain.toLowerCase() != normalizedDomain &&
          entry.sourceKind.toLowerCase() != normalizedDomain) {
        continue;
      }
      if (normalizedExact.isNotEmpty) {
        if (entry.toolName != normalizedExact &&
            entry.toolName.toLowerCase() != normalizedExact.toLowerCase()) {
          continue;
        }
        scored.add((entry: entry, tier: 0));
        continue;
      }
      final tier = _matchTier(entry, normalizedQuery, terms);
      if (tier != null) {
        scored.add((entry: entry, tier: tier));
      }
    }

    scored.sort((a, b) {
      final tierCmp = a.tier.compareTo(b.tier);
      if (tierCmp != 0) return tierCmp;
      final sourceCmp = a.entry.sourceId.compareTo(b.entry.sourceId);
      if (sourceCmp != 0) return sourceCmp;
      return a.entry.toolName.compareTo(b.entry.toolName);
    });

    final total = scored.length;
    if (normalizedOffset >= total) {
      return ToolCatalogSearchResult(
        totalMatches: total,
        offset: normalizedOffset,
        items: const [],
        hasMore: false,
      );
    }

    final budgetSingleCap = remainingContextBudgetBytes == null
        ? hardSingleEntryCapBytes
        : math.max(0, (remainingContextBudgetBytes * 0.25).floor());
    final maxSingleAllowed = math.min(hardSingleEntryCapBytes, budgetSingleCap);

    if (normalizedProperty.isNotEmpty) {
      return _searchScopedProperty(
        scored: scored,
        offset: normalizedOffset,
        limit: normalizedLimit,
        propertyPath: normalizedProperty,
        maxSingleAllowed: maxSingleAllowed,
        remainingContextBudgetBytes: remainingContextBudgetBytes,
        includeMcpAliases: includeMcpAliases,
      );
    }

    if (!includeSchema) {
      final end = math.min(total, normalizedOffset + normalizedLimit);
      final items = [
        for (var i = normalizedOffset; i < end; i++)
          _summaryItem(scored[i].entry, includeMcpAliases: includeMcpAliases),
      ];
      return ToolCatalogSearchResult(
        totalMatches: total,
        offset: normalizedOffset,
        items: items,
        hasMore: end < total,
        nextOffset: end < total ? end : null,
      );
    }

    // includeSchema == true：受 24 KiB 软上限、64 KiB & 25% 剩余预算单条上限约束。
    final pageItems = <Map<String, dynamic>>[];
    var usedBytes = 0;
    var cursor = normalizedOffset;
    var oversizedSingleEntry = false;
    final pageLimitEnd = math.min(total, normalizedOffset + normalizedLimit);

    while (cursor < pageLimitEnd) {
      final entry = scored[cursor].entry;
      final fullItem = _fullSchemaItem(
        entry,
        includeMcpAliases: includeMcpAliases,
      );
      final entryBytes = _utf8Bytes(fullItem);

      if (pageItems.isNotEmpty && usedBytes + entryBytes > softPageCapBytes) {
        // 本页已有至少 1 条且追加会越过 24 KiB 软上限 → 立即停页，游标严格前进。
        break;
      }

      if (pageItems.isEmpty && entryBytes > softPageCapBytes) {
        if (entryBytes <= maxSingleAllowed) {
          // 单条本身在 24–64 KiB 且未超 25% 剩余预算：单条独占本页完整返回。
          fullItem['oversizedSingleEntry'] = true;
          pageItems.add(fullItem);
          oversizedSingleEntry = true;
          cursor++;
          break;
        }
        // 单条极端超大（>64 KiB 或超出 25% 剩余预算）：返回结构化摘要 + 属性清单，支持 propertyPath 受控读取。
        final degraded = _oversizedDegradedItem(
          entry,
          fullSchemaBytes: _utf8Bytes(entry.inputSchema),
          includeMcpAliases: includeMcpAliases,
        );
        if (remainingContextBudgetBytes != null &&
            _utf8Bytes(degraded) > remainingContextBudgetBytes) {
          return ToolCatalogSearchResult(
            totalMatches: total,
            offset: normalizedOffset,
            items: const [],
            hasMore: false,
            errorCode: 'schemaExceedsContextBudget',
            errorMessage:
                '工具「${entry.toolName}」的参数定义超出当前剩余上下文预算，无法完整展开，请先压缩上下文或使用 propertyPath 指定属性读取。',
          );
        }
        pageItems.add(degraded);
        oversizedSingleEntry = true;
        cursor++;
        break;
      }

      if (remainingContextBudgetBytes != null &&
          usedBytes + entryBytes > remainingContextBudgetBytes) {
        if (pageItems.isNotEmpty) break;
        return ToolCatalogSearchResult(
          totalMatches: total,
          offset: normalizedOffset,
          items: const [],
          hasMore: false,
          errorCode: 'schemaExceedsContextBudget',
          errorMessage: '工具「${entry.toolName}」的参数定义超出当前剩余上下文预算，无法展开。',
        );
      }

      pageItems.add(fullItem);
      usedBytes += entryBytes;
      cursor++;
    }

    final hasMore = cursor < total;
    return ToolCatalogSearchResult(
      totalMatches: total,
      offset: normalizedOffset,
      items: pageItems,
      hasMore: hasMore,
      nextOffset: hasMore ? cursor : null,
      oversizedSingleEntry: oversizedSingleEntry,
    );
  }

  static ToolCatalogSearchResult _searchScopedProperty({
    required List<({ToolCatalogEntry entry, int tier})> scored,
    required int offset,
    required int limit,
    required String propertyPath,
    required int maxSingleAllowed,
    required int? remainingContextBudgetBytes,
    required bool includeMcpAliases,
  }) {
    final total = scored.length;
    final end = math.min(total, offset + limit);
    final items = <Map<String, dynamic>>[];
    var usedBytes = 0;
    var cursor = offset;

    while (cursor < end) {
      final entry = scored[cursor].entry;
      final resolved = _resolvePropertySubSchema(
        entry.inputSchema,
        propertyPath,
      );
      if (resolved == null) {
        items.add(
          _summaryItem(entry, includeMcpAliases: includeMcpAliases)
            ..['schemaStatus'] = 'property_not_found'
            ..['propertyPath'] = propertyPath,
        );
        cursor++;
        continue;
      }
      final subBytes = _utf8Bytes(resolved.schema);
      final budgetCap = remainingContextBudgetBytes == null
          ? hardSingleEntryCapBytes
          : math.min(hardSingleEntryCapBytes, remainingContextBudgetBytes);
      if (subBytes > budgetCap ||
          (items.isEmpty &&
              subBytes > math.max(maxSingleAllowed, softPageCapBytes))) {
        return ToolCatalogSearchResult(
          totalMatches: total,
          offset: offset,
          items: const [],
          hasMore: false,
          errorCode: 'schemaExceedsContextBudget',
          errorMessage:
              '工具「${entry.toolName}」的属性「$propertyPath」定义体积为 $subBytes B，超出当前上下文预算上限。',
        );
      }
      final item = _summaryItem(entry, includeMcpAliases: includeMcpAliases)
        ..['schemaStatus'] = 'scoped_property'
        ..['propertyPath'] = propertyPath
        ..['propertyRequired'] = resolved.required
        ..['propertySchema'] = resolved.schema;
      final itemBytes = _utf8Bytes(item);
      if (items.isNotEmpty && usedBytes + itemBytes > softPageCapBytes) {
        break;
      }
      items.add(item);
      usedBytes += itemBytes;
      cursor++;
    }

    final hasMore = cursor < total;
    return ToolCatalogSearchResult(
      totalMatches: total,
      offset: offset,
      items: items,
      hasMore: hasMore,
      nextOffset: hasMore ? cursor : null,
    );
  }

  /// 从文本中提取连续汉字片段的双字词片（2-gram），用于无空格中文自然语言查询的召回与排序。
  static Set<String> extractCjkBigrams(String text) {
    final bigrams = <String>{};
    var runStart = -1;
    for (var i = 0; i <= text.length; i++) {
      final isCjk = i < text.length && _isCjkCodeUnit(text.codeUnitAt(i));
      if (isCjk) {
        if (runStart < 0) runStart = i;
      } else if (runStart >= 0) {
        final runEnd = i;
        if (runEnd - runStart >= 2) {
          for (var j = runStart; j + 1 < runEnd; j++) {
            bigrams.add(text.substring(j, j + 2));
          }
        }
        runStart = -1;
      }
    }
    return bigrams;
  }

  static bool _isCjkCodeUnit(int cu) =>
      (cu >= 0x4E00 && cu <= 0x9FFF) || (cu >= 0x3400 && cu <= 0x4DBF);

  static int? _matchTier(
    ToolCatalogEntry entry,
    String normalizedQuery,
    List<String> terms,
  ) {
    if (terms.isEmpty) return 3;
    final nameLower = entry.toolName.toLowerCase();
    if (nameLower == normalizedQuery) return 0;
    if (nameLower.startsWith(normalizedQuery)) return 1;
    if (terms.every(nameLower.contains)) return 2;
    final haystack = [
      entry.sourceName,
      entry.domain,
      entry.toolName,
      entry.description,
      ...entry.keywords,
    ].join(' ').toLowerCase();
    if (terms.every(haystack.contains)) return 3;
    if (terms.length > 1) {
      final uniqueTerms = terms.toSet();
      final nameTokens = nameLower
          .split(RegExp(r'[_-]+'))
          .where((t) => t.isNotEmpty)
          .toSet();
      final keywordSet = entry.keywords.map((k) => k.toLowerCase()).toSet();
      var matched = 0;
      var hasStrongHit = false;
      for (final term in uniqueTerms) {
        if (haystack.contains(term)) {
          matched++;
          if (term == nameLower ||
              (term.length >= 3 && nameTokens.contains(term)) ||
              keywordSet.contains(term)) {
            hasStrongHit = true;
          }
        }
      }
      // 3 词以上查询要求至少命中 2 词或精确命中工具名/关键词，避免单泛词蹭中无关工具。
      final minHits = uniqueTerms.length >= 3 ? 2 : 1;
      if (matched >= minHits || hasStrongHit) {
        return 4 + (uniqueTerms.length - matched);
      }
    }
    final queryBigrams = extractCjkBigrams(normalizedQuery);
    if (queryBigrams.isNotEmpty) {
      var matchedBigrams = 0;
      for (final bg in queryBigrams) {
        if (haystack.contains(bg)) {
          matchedBigrams++;
        }
      }
      var matchedAscii = 0;
      for (final term in terms) {
        if (term.length >= 3 &&
            extractCjkBigrams(term).isEmpty &&
            haystack.contains(term)) {
          matchedAscii++;
        }
      }
      // 纯中文无空格查询按双字词片召回，要求至少命中 2 个双字词片（或中英混查命中 1 个词片 + 1 个长度≥3的英文词），
      // 防止单泛字误召回无关工具。
      if (matchedBigrams >= 2 || (matchedBigrams >= 1 && matchedAscii >= 1)) {
        final missCount = queryBigrams.length - matchedBigrams;
        return 100 + missCount * 4 - math.min(3, matchedAscii);
      }
    }
    return null;
  }

  static Map<String, dynamic> _summaryItem(
    ToolCatalogEntry entry, {
    required bool includeMcpAliases,
  }) {
    final schemaInfo = _extractTopLevelParams(entry.inputSchema);
    return {
      'sourceKind': entry.sourceKind,
      'sourceId': entry.sourceId,
      'sourceName': entry.sourceName,
      if (entry.domain.isNotEmpty) 'domain': entry.domain,
      if (includeMcpAliases && entry.sourceKind == 'mcp') ...{
        'serverId': entry.sourceId,
        'serverName': entry.sourceName,
      },
      'toolName': entry.toolName,
      'description': entry.description,
      'activationMode': entry.activationMode,
      'requiredParams': schemaInfo.requiredParams,
      'paramNames': schemaInfo.paramNames,
      'definitionRevision': entry.definitionRevision,
      'schemaBytes': _utf8Bytes(entry.inputSchema),
      'schemaStatus': 'summary',
    };
  }

  static Map<String, dynamic> _fullSchemaItem(
    ToolCatalogEntry entry, {
    required bool includeMcpAliases,
  }) {
    return _summaryItem(entry, includeMcpAliases: includeMcpAliases)
      ..['schemaStatus'] = 'full'
      ..['inputSchema'] = entry.inputSchema;
  }

  static Map<String, dynamic> _oversizedDegradedItem(
    ToolCatalogEntry entry, {
    required int fullSchemaBytes,
    required bool includeMcpAliases,
  }) {
    final props = entry.inputSchema['properties'];
    final requiredSet = _requiredSet(entry.inputSchema);
    final propertySummaries = <Map<String, dynamic>>[];
    if (props is Map) {
      for (final key in props.keys.cast<String>()) {
        final rawProp = props[key];
        final propMap = rawProp is Map ? rawProp : const <String, dynamic>{};
        final rawDesc = propMap['description'];
        final desc = rawDesc is String
            ? (rawDesc.length > 160 ? '${rawDesc.substring(0, 160)}…' : rawDesc)
            : '';
        propertySummaries.add({
          'name': key,
          if (propMap['type'] is String) 'type': propMap['type'],
          'required': requiredSet.contains(key),
          if (desc.isNotEmpty) 'description': desc,
          'schemaBytes': _utf8Bytes(rawProp),
        });
      }
    }
    return _summaryItem(entry, includeMcpAliases: includeMcpAliases)
      ..['schemaStatus'] = 'oversized_requires_scoped_read'
      ..['schemaBytes'] = fullSchemaBytes
      ..['propertySummaries'] = propertySummaries
      ..['scopedReadHint'] =
          '该工具参数定义较大，可传 tool="${entry.toolName}" 与 propertyPath="<属性名>" 读取指定顶层属性的完整定义。';
  }

  static ({List<String> requiredParams, List<String> paramNames})
  _extractTopLevelParams(Map<String, dynamic> schema) {
    final requiredSet = _requiredSet(schema);
    final props = schema['properties'];
    final paramNames = props is Map
        ? props.keys.map((k) => k.toString()).toList(growable: false)
        : const <String>[];
    final requiredParams = [
      for (final name in paramNames)
        if (requiredSet.contains(name)) name,
      for (final req in requiredSet)
        if (!paramNames.contains(req)) req,
    ];
    return (requiredParams: requiredParams, paramNames: paramNames);
  }

  static Set<String> _requiredSet(Map<String, dynamic> schema) {
    final raw = schema['required'];
    if (raw is! List) return const {};
    return {
      for (final item in raw)
        if (item is String && item.isNotEmpty) item,
    };
  }

  static ({Map<String, dynamic> schema, bool required})?
  _resolvePropertySubSchema(Map<String, dynamic> rootSchema, String path) {
    final segments = path
        .split('.')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    Map<String, dynamic> current = rootSchema;
    var isRequired = false;
    for (final segment in segments) {
      final props = current['properties'];
      if (props is! Map || !props.containsKey(segment)) return null;
      isRequired = _requiredSet(current).contains(segment);
      final next = props[segment];
      if (next is! Map) return null;
      current = Map<String, dynamic>.from(next);
    }
    return (schema: canonicalizeJsonMap(current), required: isRequired);
  }

  static int _utf8Bytes(Object? value) => utf8.encode(jsonEncode(value)).length;
}
