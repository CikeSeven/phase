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
    int wrapperOverheadBytes = 0,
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

    final normalizedOverhead = math.max(0, wrapperOverheadBytes);
    final payloadBudgetBytes = math.max(
      0,
      maxResultPayloadBytes - normalizedOverhead,
    );
    final effectiveRemainingBudget = remainingContextBudgetBytes == null
        ? null
        : math.max(0, remainingContextBudgetBytes - normalizedOverhead);
    final budgetSingleCap = effectiveRemainingBudget == null
        ? hardSingleEntryCapBytes
        : math.max(0, (effectiveRemainingBudget * 0.25).floor());
    final maxSingleAllowed = math.min(
      hardSingleEntryCapBytes,
      math.min(budgetSingleCap, payloadBudgetBytes),
    );

    if (normalizedProperty.isNotEmpty) {
      return _searchScopedProperty(
        scored: scored,
        offset: normalizedOffset,
        limit: normalizedLimit,
        propertyPath: normalizedProperty,
        maxSingleAllowed: maxSingleAllowed,
        remainingContextBudgetBytes: effectiveRemainingBudget,
        payloadBudgetBytes: payloadBudgetBytes,
        includeMcpAliases: includeMcpAliases,
      );
    }

    if (!includeSchema) {
      final end = math.min(total, normalizedOffset + normalizedLimit);
      final items = <Map<String, dynamic>>[];
      var usedBytes = 0;
      var cursor = normalizedOffset;
      while (cursor < end) {
        final entry = scored[cursor].entry;
        var item = _summaryItem(entry, includeMcpAliases: includeMcpAliases);
        var itemBytes = _utf8Bytes(item) + (items.isEmpty ? 0 : 1);
        if (items.isEmpty && itemBytes > payloadBudgetBytes) {
          // 首页首条摘要自身超过回执预算时，先收缩为有界摘要，确保 JSON 与翻页游标完整。
          item = _boundedSummaryItem(
            entry,
            includeMcpAliases: includeMcpAliases,
          );
          itemBytes = _utf8Bytes(item);
          if (itemBytes > payloadBudgetBytes) {
            return ToolCatalogSearchResult(
              totalMatches: total,
              offset: normalizedOffset,
              items: const [],
              hasMore: false,
              errorCode: 'schemaExceedsContextBudget',
              errorMessage: '工具「${entry.toolName}」的摘要体积超出当前回执预算上限。',
            );
          }
        } else if (items.isNotEmpty &&
            usedBytes + itemBytes > payloadBudgetBytes) {
          break;
        }
        items.add(item);
        usedBytes += itemBytes;
        cursor++;
      }
      return ToolCatalogSearchResult(
        totalMatches: total,
        offset: normalizedOffset,
        items: items,
        hasMore: cursor < total,
        nextOffset: cursor < total ? cursor : null,
      );
    }

    // includeSchema == true：受 24 KiB 软上限、64 KiB & 25% 剩余预算单条上限及整页回执硬上限约束。
    final pageItems = <Map<String, dynamic>>[];
    var usedBytes = 0;
    var cursor = normalizedOffset;
    var oversizedSingleEntry = false;
    final pageLimitEnd = math.min(total, normalizedOffset + normalizedLimit);
    final effectiveSoftPageCap = math.min(softPageCapBytes, payloadBudgetBytes);

    while (cursor < pageLimitEnd) {
      final entry = scored[cursor].entry;
      final fullItem = _fullSchemaItem(
        entry,
        includeMcpAliases: includeMcpAliases,
      );
      final entryBytes = _utf8Bytes(fullItem) + (pageItems.isEmpty ? 0 : 1);

      if (pageItems.isNotEmpty &&
          usedBytes + entryBytes > effectiveSoftPageCap) {
        // 本页已有至少 1 条且追加会越过 24 KiB 软上限 → 立即停页，游标严格前进。
        break;
      }

      if (pageItems.isEmpty && entryBytes > effectiveSoftPageCap) {
        if (entryBytes <= maxSingleAllowed) {
          // 单条本身在 24–64 KiB 且未超 25% 剩余预算与整页回执上限：单条独占本页完整返回。
          fullItem['oversizedSingleEntry'] = true;
          final markedBytes = _utf8Bytes(fullItem);
          if (markedBytes <= maxSingleAllowed) {
            pageItems.add(fullItem);
            oversizedSingleEntry = true;
            cursor++;
            break;
          }
          fullItem.remove('oversizedSingleEntry');
        }
        // 单条极端超大（>64 KiB 或超出 25% 剩余预算）：返回结构化摘要 + 属性清单，支持 propertyPath 受控读取。
        final degraded = _oversizedDegradedItem(
          entry,
          fullSchemaBytes: _utf8Bytes(entry.inputSchema),
          includeMcpAliases: includeMcpAliases,
        );
        final degradedBytes = _utf8Bytes(degraded);
        if ((effectiveRemainingBudget != null &&
                degradedBytes > effectiveRemainingBudget) ||
            degradedBytes > payloadBudgetBytes) {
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

      if ((effectiveRemainingBudget != null &&
              usedBytes + entryBytes > effectiveRemainingBudget) ||
          usedBytes + entryBytes > payloadBudgetBytes) {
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
    required int payloadBudgetBytes,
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
        final item = _summaryItem(entry, includeMcpAliases: includeMcpAliases)
          ..['schemaStatus'] = 'property_not_found'
          ..['propertyPath'] = propertyPath;
        final itemBytes = _utf8Bytes(item) + (items.isEmpty ? 0 : 1);
        if (items.isNotEmpty && usedBytes + itemBytes > payloadBudgetBytes) {
          break;
        }
        items.add(item);
        usedBytes += itemBytes;
        cursor++;
        continue;
      }
      final subBytes = _utf8Bytes(resolved.schema);
      final budgetCap = math.min(
        payloadBudgetBytes,
        remainingContextBudgetBytes == null
            ? hardSingleEntryCapBytes
            : math.min(hardSingleEntryCapBytes, remainingContextBudgetBytes),
      );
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
      final itemBytes = _utf8Bytes(item) + (items.isEmpty ? 0 : 1);
      // 完整序列化条目（含包装）及累计结果同时受软分页上限、剩余上下文预算与整页回执硬上限约束。
      final effectivePageCap = math.min(
        payloadBudgetBytes,
        remainingContextBudgetBytes == null
            ? softPageCapBytes
            : math.min(softPageCapBytes, remainingContextBudgetBytes),
      );
      final singleItemCap = math.min(
        payloadBudgetBytes,
        remainingContextBudgetBytes == null
            ? math.max(maxSingleAllowed, softPageCapBytes)
            : math.min(
                math.max(maxSingleAllowed, softPageCapBytes),
                remainingContextBudgetBytes,
              ),
      );
      if (items.isEmpty && itemBytes > singleItemCap) {
        return ToolCatalogSearchResult(
          totalMatches: total,
          offset: offset,
          items: const [],
          hasMore: false,
          errorCode: 'schemaExceedsContextBudget',
          errorMessage:
              '工具「${entry.toolName}」的属性「$propertyPath」完整回执体积为 $itemBytes B，超出当前剩余上下文预算。',
        );
      }
      if (items.isNotEmpty && usedBytes + itemBytes > effectivePageCap) {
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

  static Map<String, dynamic> _boundedSummaryItem(
    ToolCatalogEntry entry, {
    required bool includeMcpAliases,
  }) {
    final schemaInfo = _extractTopLevelParams(entry.inputSchema);
    final clippedDesc = entry.description.length > 240
        ? '${entry.description.substring(0, 240)}…'
        : entry.description;
    const maxParams = 32;
    final clippedParams = schemaInfo.paramNames.length > maxParams
        ? schemaInfo.paramNames.take(maxParams).toList(growable: false)
        : schemaInfo.paramNames;
    final clippedRequired = schemaInfo.requiredParams.length > maxParams
        ? schemaInfo.requiredParams.take(maxParams).toList(growable: false)
        : schemaInfo.requiredParams;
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
      'description': clippedDesc,
      'activationMode': entry.activationMode,
      'requiredParams': clippedRequired,
      'paramNames': clippedParams,
      if (schemaInfo.paramNames.length > maxParams) ...{
        'paramNamesTruncated': true,
        'totalParamCount': schemaInfo.paramNames.length,
      },
      'summaryBounded': true,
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
      current = _derefLocalRootSchema(rootSchema, current);
      final props = current['properties'];
      if (props is! Map || !props.containsKey(segment)) return null;
      isRequired = _requiredSet(current).contains(segment);
      final next = props[segment];
      if (next is! Map) return null;
      current = Map<String, dynamic>.from(next);
    }
    final withLocalDefs = _attachLocalRefDefs(rootSchema, current);
    return (schema: canonicalizeJsonMap(withLocalDefs), required: isRequired);
  }

  /// 若当前节点直接通过本地 `#/$defs/...` 或 `#/definitions/...` 引用定义，沿本地指针解引用（带循环保护）。
  static Map<String, dynamic> _derefLocalRootSchema(
    Map<String, dynamic> rootSchema,
    Map<String, dynamic> node,
  ) {
    var current = node;
    final visited = <String>{};
    while (current[r'$ref'] is String) {
      final ref = current[r'$ref'] as String;
      if (!visited.add(ref)) break;
      final resolved = _lookupLocalRef(rootSchema, ref);
      if (resolved == null) break;
      current = resolved;
    }
    return current;
  }

  /// 收集属性子 Schema 传递依赖的全部本地 `$defs` / `definitions`，避免按属性展开时产生悬空 `$ref`。
  static Map<String, dynamic> _attachLocalRefDefs(
    Map<String, dynamic> rootSchema,
    Map<String, dynamic> subSchema,
  ) {
    final collectedDefs = <String, dynamic>{};
    final collectedDefinitions = <String, dynamic>{};
    final visitedRefs = <String>{};

    void scan(Object? node) {
      if (node is List) {
        for (final item in node) {
          scan(item);
        }
        return;
      }
      if (node is! Map) return;
      final ref = node[r'$ref'];
      if (ref is String && visitedRefs.add(ref)) {
        final parsed = _parseLocalRef(ref);
        if (parsed != null) {
          final target = _lookupLocalRef(rootSchema, ref);
          if (target != null) {
            if (parsed.container == r'$defs') {
              collectedDefs[parsed.name] = target;
            } else {
              collectedDefinitions[parsed.name] = target;
            }
            scan(target);
          }
        }
      }
      for (final value in node.values) {
        scan(value);
      }
    }

    scan(subSchema);
    if (collectedDefs.isEmpty && collectedDefinitions.isEmpty) {
      return subSchema;
    }
    return {
      ...subSchema,
      if (collectedDefs.isNotEmpty)
        r'$defs': {
          if (subSchema[r'$defs'] is Map)
            ...Map<String, dynamic>.from(subSchema[r'$defs'] as Map),
          ...collectedDefs,
        },
      if (collectedDefinitions.isNotEmpty)
        'definitions': {
          if (subSchema['definitions'] is Map)
            ...Map<String, dynamic>.from(subSchema['definitions'] as Map),
          ...collectedDefinitions,
        },
    };
  }

  static ({String container, String name})? _parseLocalRef(String ref) {
    for (final prefix in const [r'#/$defs/', '#/definitions/']) {
      if (ref.startsWith(prefix)) {
        final rawName = ref.substring(prefix.length);
        if (rawName.isEmpty || rawName.contains('/')) return null;
        final decoded = rawName.replaceAll('~1', '/').replaceAll('~0', '~');
        final container = prefix == r'#/$defs/' ? r'$defs' : 'definitions';
        return (container: container, name: decoded);
      }
    }
    return null;
  }

  static Map<String, dynamic>? _lookupLocalRef(
    Map<String, dynamic> rootSchema,
    String ref,
  ) {
    final parsed = _parseLocalRef(ref);
    if (parsed == null) return null;
    final bag = rootSchema[parsed.container];
    if (bag is! Map) return null;
    final target = bag[parsed.name];
    return target is Map ? Map<String, dynamic>.from(target) : null;
  }

  static int _utf8Bytes(Object? value) => utf8.encode(jsonEncode(value)).length;
}
