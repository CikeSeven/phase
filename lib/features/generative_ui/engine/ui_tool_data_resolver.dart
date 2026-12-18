import 'dart:collection';
import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import 'ui_limits.dart';

/// 工具数据解析与归一化预算配置。
class UiToolDataBudget {
  const UiToolDataBudget({
    this.maxInputBytes = UiResourceLimits.maxToolDataInputBytes,
    this.maxDepth = UiResourceLimits.maxToolDataDepth,
    this.maxNodes = UiResourceLimits.maxToolDataNodes,
    this.maxListItems = UiResourceLimits.maxCollectionItems,
    this.maxMapEntries = UiResourceLimits.maxToolDataMapEntries,
    this.maxStringLength = UiResourceLimits.maxToolDataStringLength,
    this.maxSnapshotBytes = UiResourceLimits.maxToolDataSnapshotBytes,
  });

  static const standard = UiToolDataBudget();

  final int maxInputBytes;
  final int maxDepth;
  final int maxNodes;
  final int maxListItems;
  final int maxMapEntries;
  final int maxStringLength;
  final int maxSnapshotBytes;

  @override
  bool operator ==(Object other) =>
      other is UiToolDataBudget &&
      other.maxInputBytes == maxInputBytes &&
      other.maxDepth == maxDepth &&
      other.maxNodes == maxNodes &&
      other.maxListItems == maxListItems &&
      other.maxMapEntries == maxMapEntries &&
      other.maxStringLength == maxStringLength &&
      other.maxSnapshotBytes == maxSnapshotBytes;

  @override
  int get hashCode => Object.hash(
    maxInputBytes,
    maxDepth,
    maxNodes,
    maxListItems,
    maxMapEntries,
    maxStringLength,
    maxSnapshotBytes,
  );
}

/// 结构化工具结果数据绑定解析器（对齐 Issue #43 §4.2 与设计稿场景 ⑥ / ⑥b）。
///
/// 职责边界：
/// - 仅解析当前分支上已授权且已成功的 [ToolCallRecord]，保证来源准确、数据与代码分离；
/// - 区分异步加载中/工具执行中与真实缺失/失败；历史已成功快照保持冻结以保证回放一致；
/// - 在解析前和递归归一化阶段强制执行输入体积、深度、节点数、对象键数/列数、
///   单字符串长度与总快照体积预算，超限时显式标记 `truncated` 或返回预算错误；
/// - 内置受限 LRU 解析缓存，避免渲染热点路径对同一工具回执重复解码。
abstract final class UiToolDataResolver {
  static const int _maxParsedCacheEntries = 64;
  static final LinkedHashMap<Object, _CachedResolvedPayload> _parsedCache =
      LinkedHashMap<Object, _CachedResolvedPayload>();

  /// 清空解析缓存（供测试或内存回收按需调用）。
  static void clearCache() => _parsedCache.clear();

  /// 为 [doc.dataSources] 批量解析只读数据快照。
  ///
  /// [branchToolCalls] 必须仅包含当前会话当前分支上的工具调用记录。
  static Map<String, UiDataSnapshot> resolveAll({
    required UiDocument doc,
    required Map<String, ToolCallRecord> branchToolCalls,
    Map<String, UiDataSnapshot> existingSnapshots = const {},
    bool isLoading = false,
    UiToolDataBudget budget = UiToolDataBudget.standard,
    DateTime? now,
  }) {
    final result = <String, UiDataSnapshot>{};
    final timestamp = now ?? DateTime.now();

    for (final decl in doc.dataSources) {
      // 历史回放默认优先沿用已成功冻结的只读快照，保持可重现性
      final cached = existingSnapshots[decl.name];
      if (cached != null && cached.isResolved) {
        result[decl.name] = cached;
        continue;
      }
      result[decl.name] = resolveOne(
        decl: decl,
        branchToolCalls: branchToolCalls,
        isLoading: isLoading,
        budget: budget,
        now: timestamp,
      );
    }
    return result;
  }

  /// 解析单个 `<data>` 声明。
  static UiDataSnapshot resolveOne({
    required UiDataDecl decl,
    required Map<String, ToolCallRecord> branchToolCalls,
    bool isLoading = false,
    UiToolDataBudget budget = UiToolDataBudget.standard,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final record = _locateRecord(decl.source, branchToolCalls);
    if (record == null) {
      if (isLoading) {
        return UiDataSnapshot(
          name: decl.name,
          sourceId: decl.source,
          toolName: '',
          sourceLabel: decl.source,
          capturedAt: timestamp,
          recordCount: 0,
          data: const <Object?>[],
          loading: true,
        );
      }
      return UiDataSnapshot(
        name: decl.name,
        sourceId: decl.source,
        toolName: '',
        sourceLabel: decl.source,
        capturedAt: timestamp,
        recordCount: 0,
        data: const <Object?>[],
        error: '引用的工具数据不存在或不在当前分支',
      );
    }

    if (record.status == ToolCallStatus.prepared ||
        record.status == ToolCallStatus.awaitingConfirmation ||
        record.status == ToolCallStatus.executing) {
      return UiDataSnapshot(
        name: decl.name,
        sourceId: record.id,
        toolName: record.toolName,
        sourceLabel: _sourceLabel(record),
        capturedAt: record.createdAt,
        recordCount: 0,
        data: const <Object?>[],
        loading: true,
      );
    }

    if (record.status != ToolCallStatus.succeeded) {
      return UiDataSnapshot(
        name: decl.name,
        sourceId: record.id,
        toolName: record.toolName,
        sourceLabel: _sourceLabel(record),
        capturedAt: record.finishedAt ?? timestamp,
        recordCount: 0,
        data: const <Object?>[],
        error: '工具未成功完成，无法读取数据',
      );
    }

    final rawResult = record.result ?? '';
    final cacheKey = (
      record.id,
      record.status,
      record.finishedAt?.microsecondsSinceEpoch ?? 0,
      rawResult.length,
      rawResult.hashCode,
      decl.field ?? '',
      budget,
    );
    var payload = _parsedCache.remove(cacheKey);
    if (payload == null) {
      payload = _parseAndBound(
        rawResult,
        fieldPath: decl.field,
        budget: budget,
      );
      _parsedCache[cacheKey] = payload;
      while (_parsedCache.length > _maxParsedCacheEntries) {
        _parsedCache.remove(_parsedCache.keys.first);
      }
    } else {
      // LRU 刷新位置
      _parsedCache[cacheKey] = payload;
    }

    if (payload.error != null) {
      return UiDataSnapshot(
        name: decl.name,
        sourceId: record.id,
        toolName: record.toolName,
        sourceLabel: _sourceLabel(record),
        capturedAt: record.finishedAt ?? timestamp,
        recordCount: 0,
        data: const <Object?>[],
        error: payload.error,
        truncated: payload.truncated,
      );
    }

    return UiDataSnapshot(
      name: decl.name,
      sourceId: record.id,
      toolName: record.toolName,
      sourceLabel: _sourceLabel(record),
      capturedAt: record.finishedAt ?? timestamp,
      recordCount: payload.recordCount,
      data: payload.data,
      truncated: payload.truncated,
    );
  }

  static _CachedResolvedPayload _parseAndBound(
    String rawResult, {
    required String? fieldPath,
    required UiToolDataBudget budget,
  }) {
    final tracker = _BudgetTracker(budget);
    final extracted = _extractStructuredData(rawResult, tracker);
    if (extracted.error != null) {
      return _CachedResolvedPayload(
        data: const <Object?>[],
        recordCount: 0,
        truncated: tracker.truncated,
        error: extracted.error,
      );
    }
    final selected = fieldPath != null && fieldPath.isNotEmpty
        ? _readFieldPath(extracted.data, fieldPath)
        : extracted.data;
    final bounded = _boundValue(selected, tracker, depth: 0);
    final count = bounded is List
        ? bounded.length
        : (bounded is Map ? bounded.length : (bounded == null ? 0 : 1));
    return _CachedResolvedPayload(
      data: bounded,
      recordCount: count,
      truncated: tracker.truncated,
    );
  }

  static ToolCallRecord? _locateRecord(
    String source,
    Map<String, ToolCallRecord> branchToolCalls,
  ) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return null;

    // 1. 直接 ID 匹配或 `tool:<id>`
    final rawId = trimmed.startsWith('tool:') ? trimmed.substring(5) : trimmed;
    if (branchToolCalls.containsKey(rawId)) return branchToolCalls[rawId];

    // 2. `tool:latest:<toolName>` 或 `tool:<toolName>#<hint>`
    if (rawId.startsWith('latest:')) {
      final toolName = rawId.substring(7).trim();
      return _latestMatching(branchToolCalls.values, toolName: toolName);
    }
    if (rawId.contains('#')) {
      final idx = rawId.indexOf('#');
      final toolName = rawId.substring(0, idx).trim();
      final hint = rawId.substring(idx + 1).trim().toLowerCase();
      return _latestMatching(
        branchToolCalls.values,
        toolName: toolName,
        hint: hint,
      );
    }
    // 3. 退回按工具名取最近一次调用（优先成功，其次仍在进行中的调用）
    return _latestMatching(branchToolCalls.values, toolName: rawId);
  }

  static ToolCallRecord? _latestMatching(
    Iterable<ToolCallRecord> records, {
    required String toolName,
    String? hint,
  }) {
    ToolCallRecord? bestSucceeded;
    ToolCallRecord? bestInFlight;
    for (final rec in records) {
      if (rec.toolName != toolName) continue;
      if (hint != null && hint.isNotEmpty) {
        final target = (rec.target ?? '').toLowerCase();
        final pathArg = (rec.arguments['path']?.toString() ?? '').toLowerCase();
        final queryArg = (rec.arguments['query']?.toString() ?? '')
            .toLowerCase();
        if (!target.contains(hint) &&
            !pathArg.contains(hint) &&
            !queryArg.contains(hint)) {
          continue;
        }
      }
      if (rec.status == ToolCallStatus.succeeded) {
        if (bestSucceeded == null ||
            rec.createdAt.isAfter(bestSucceeded.createdAt)) {
          bestSucceeded = rec;
        }
      } else if (rec.status == ToolCallStatus.prepared ||
          rec.status == ToolCallStatus.awaitingConfirmation ||
          rec.status == ToolCallStatus.executing) {
        if (bestInFlight == null ||
            rec.createdAt.isAfter(bestInFlight.createdAt)) {
          bestInFlight = rec;
        }
      }
    }
    return bestSucceeded ?? bestInFlight;
  }

  static String _sourceLabel(ToolCallRecord record) {
    final path = record.arguments['path']?.toString();
    if (path != null && path.isNotEmpty) {
      final seg = path.split('/').last;
      if (seg.isNotEmpty) return seg;
    }
    if (record.target != null && record.target!.isNotEmpty) {
      return record.target!;
    }
    return record.toolName;
  }

  static bool _looksLikeJsonObjectOrArray(String text) {
    if (text.length < 2) return false;
    final first = text.codeUnitAt(0);
    return first == 0x7B /* { */ || first == 0x5B /* [ */;
  }

  static bool _exceedsUtf8ByteLimit(String text, int maxBytes) {
    // 任意 UTF-16 码元至少占 1 字节 UTF-8，可直接快速判定超限
    if (text.length > maxBytes) return true;
    // 最坏情况每码元占 3 字节 UTF-8，低于 1/3 时必不超限，免去整串编码
    if (text.length * 3 <= maxBytes) return false;
    return utf8.encode(text).length > maxBytes;
  }

  /// 按 UTF-8 字节上限安全截取文本前缀，尽量在最后一个换行处对齐且不劈断代理对。
  static String _sliceWithinUtf8Bytes(
    String text,
    int maxBytes, {
    required bool preferNewlineBoundary,
  }) {
    var bytes = 0;
    var cutIndex = 0;
    var lastNewline = -1;
    final len = text.length;
    for (var i = 0; i < len; i++) {
      final cu = text.codeUnitAt(i);
      int charBytes;
      var step = 1;
      if (cu <= 0x7F) {
        charBytes = 1;
      } else if (cu <= 0x7FF) {
        charBytes = 2;
      } else if (cu >= 0xD800 &&
          cu <= 0xDBFF &&
          i + 1 < len &&
          text.codeUnitAt(i + 1) >= 0xDC00 &&
          text.codeUnitAt(i + 1) <= 0xDFFF) {
        charBytes = 4;
        step = 2;
      } else {
        charBytes = 3;
      }
      if (bytes + charBytes > maxBytes) break;
      bytes += charBytes;
      cutIndex = i + step;
      if (cu == 0x0A /* \n */ ) {
        lastNewline = cutIndex;
      }
      if (step == 2) i++;
    }
    if (preferNewlineBoundary && lastNewline > 0) {
      return text.substring(0, lastNewline);
    }
    return text.substring(0, cutIndex);
  }

  static _ExtractResult _extractStructuredData(
    String rawInput,
    _BudgetTracker tracker,
  ) {
    final raw = rawInput.trim();
    if (raw.isEmpty) return const _ExtractResult(data: <Object?>[]);

    final maxInputBytes = tracker.budget.maxInputBytes;
    final inputTooLarge = _exceedsUtf8ByteLimit(raw, maxInputBytes);

    // 1. JSON 对象或数组：超大 JSON 在解码前直接按预算拦断，避免在 UI 线程全量解码
    if (_looksLikeJsonObjectOrArray(raw)) {
      if (inputTooLarge) {
        tracker.truncated = true;
        return const _ExtractResult(
          data: <Object?>[],
          error: '工具返回数据超过大小上限，无法直接绑定',
        );
      }
      final last = raw.codeUnitAt(raw.length - 1);
      final balancedEnds =
          (raw.codeUnitAt(0) == 0x7B && last == 0x7D) ||
          (raw.codeUnitAt(0) == 0x5B && last == 0x5D);
      if (balancedEnds) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            // 常见包装字段解包（例如 read_file 的 `text` 或扩展工具的 `content` 回执）
            final innerRaw = decoded['text'] ?? decoded['content'];
            if (innerRaw is String) {
              final inner = innerRaw.trim();
              if (inner.isNotEmpty) {
                final innerTooLarge = _exceedsUtf8ByteLimit(
                  inner,
                  maxInputBytes,
                );
                if (_looksLikeJsonObjectOrArray(inner)) {
                  if (innerTooLarge) {
                    tracker.truncated = true;
                    return const _ExtractResult(
                      data: <Object?>[],
                      error: '工具返回数据超过大小上限，无法直接绑定',
                    );
                  }
                  try {
                    return _ExtractResult(data: jsonDecode(inner));
                  } on FormatException {
                    // 回退按 CSV 解析
                  }
                }
                final boundedInner = innerTooLarge
                    ? () {
                        tracker.truncated = true;
                        return _sliceWithinUtf8Bytes(
                          inner,
                          maxInputBytes,
                          preferNewlineBoundary: true,
                        );
                      }()
                    : inner;
                final csv = _tryParseCsv(boundedInner, tracker);
                if (csv != null) return _ExtractResult(data: csv);
              }
            }
            return _ExtractResult(data: decoded);
          }
          return _ExtractResult(data: decoded);
        } on FormatException {
          // 继续按 CSV 或纯文本行解析
        }
      }
    }

    // 超大非 JSON 文本在按行解析前先截断到输入字节上限
    final boundedText = inputTooLarge
        ? () {
            tracker.truncated = true;
            return _sliceWithinUtf8Bytes(
              raw,
              maxInputBytes,
              preferNewlineBoundary: true,
            );
          }()
        : raw;

    // 2. CSV / TSV 自动解析（典型场景：read_file 读取 .csv）
    final csv = _tryParseCsv(boundedText, tracker);
    if (csv != null) return _ExtractResult(data: csv);

    // 3. 按行流式拆分为结构化列表（避免一次性分配全量行数组）
    final lines = _takeNonEmptyLines(
      boundedText,
      maxLines: tracker.budget.maxListItems,
      tracker: tracker,
    );
    return _ExtractResult(
      data: [
        for (var i = 0; i < lines.length; i++)
          {'index': i + 1, 'text': lines[i]},
      ],
    );
  }

  static List<String> _takeNonEmptyLines(
    String text, {
    required int maxLines,
    required _BudgetTracker tracker,
  }) {
    final result = <String>[];
    var start = 0;
    final len = text.length;
    while (start < len) {
      var nl = text.indexOf('\n', start);
      if (nl < 0) nl = len;
      final end = (nl > start && text.codeUnitAt(nl - 1) == 0x0D /* \r */ )
          ? nl - 1
          : nl;
      final line = text.substring(start, end).trim();
      start = nl + 1;
      if (line.isEmpty) continue;
      if (result.length >= maxLines) {
        tracker.truncated = true;
        break;
      }
      result.add(line);
    }
    return result;
  }

  static List<Map<String, Object?>>? _tryParseCsv(
    String raw,
    _BudgetTracker tracker,
  ) {
    final lines = _takeNonEmptyLines(
      raw,
      maxLines: tracker.budget.maxListItems + 1,
      tracker: tracker,
    );
    if (lines.length < 2) return null;
    final delimiter = lines.first.contains('\t') && !lines.first.contains(',')
        ? '\t'
        : ',';
    final headers = _splitCsvLine(
      lines.first,
      delimiter,
      maxCols: tracker.budget.maxMapEntries,
      maxCellLength: tracker.budget.maxStringLength,
      tracker: tracker,
    );
    if (headers.length < 2) return null;

    final rows = <Map<String, Object?>>[];
    for (var i = 1; i < lines.length; i++) {
      final cols = _splitCsvLine(
        lines[i],
        delimiter,
        maxCols: headers.length,
        maxCellLength: tracker.budget.maxStringLength,
        tracker: tracker,
      );
      if (cols.length < 2) continue;
      final row = <String, Object?>{};
      for (var c = 0; c < headers.length; c++) {
        final key = headers[c];
        final cell = c < cols.length ? cols[c] : '';
        final numVal = double.tryParse(cell);
        row[key] = (numVal != null && numVal.isFinite) ? numVal : cell;
      }
      rows.add(row);
    }
    return rows.isEmpty ? null : rows;
  }

  static List<String> _splitCsvLine(
    String line,
    String delimiter, {
    required int maxCols,
    required int maxCellLength,
    required _BudgetTracker tracker,
  }) {
    final result = <String>[];
    final buf = StringBuffer();
    var cellLen = 0;
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          if (cellLen < maxCellLength) {
            buf.write('"');
            cellLen++;
          } else {
            tracker.truncated = true;
          }
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (!inQuotes && ch == delimiter) {
        result.add(buf.toString().trim());
        buf.clear();
        cellLen = 0;
        if (result.length >= maxCols) {
          tracker.truncated = true;
          return result;
        }
      } else {
        if (cellLen < maxCellLength) {
          buf.write(ch);
          cellLen++;
        } else {
          tracker.truncated = true;
        }
      }
    }
    result.add(buf.toString().trim());
    return result;
  }

  static Object? _readFieldPath(Object? root, String fieldPath) {
    Object? cur = root;
    for (final segment in fieldPath.split('.')) {
      final key = segment.trim();
      if (key.isEmpty) continue;
      if (cur is Map) {
        cur = cur[key];
      } else if (cur is List) {
        final idx = int.tryParse(key);
        cur = (idx != null && idx >= 0 && idx < cur.length) ? cur[idx] : null;
      } else {
        return null;
      }
    }
    return cur;
  }

  /// 递归归一化并强制施加深度、节点数、列表项数、对象键数、单字符串长度与总快照字节预算。
  static Object? _boundValue(
    Object? value,
    _BudgetTracker tracker, {
    required int depth,
  }) {
    if (tracker.exhausted) {
      tracker.truncated = true;
      return null;
    }
    tracker.nodes++;

    if (value == null) {
      tracker.estimatedBytes += 4;
      return null;
    }
    if (value is bool) {
      tracker.estimatedBytes += 5;
      return value;
    }
    if (value is num) {
      if (!value.isFinite) return null;
      tracker.estimatedBytes += 12;
      return value;
    }
    if (value is String) {
      return _boundString(value, tracker);
    }
    if (value is List) {
      if (depth >= tracker.budget.maxDepth) {
        if (value.isNotEmpty) tracker.truncated = true;
        tracker.estimatedBytes += 2;
        return const <Object?>[];
      }
      final out = <Object?>[];
      tracker.estimatedBytes += 2;
      final cap = value.length > tracker.budget.maxListItems
          ? tracker.budget.maxListItems
          : value.length;
      if (value.length > tracker.budget.maxListItems) {
        tracker.truncated = true;
      }
      for (var i = 0; i < cap; i++) {
        if (tracker.exhausted) {
          tracker.truncated = true;
          break;
        }
        out.add(_boundValue(value[i], tracker, depth: depth + 1));
      }
      return List<Object?>.unmodifiable(out);
    }
    if (value is Map) {
      if (depth >= tracker.budget.maxDepth) {
        if (value.isNotEmpty) tracker.truncated = true;
        tracker.estimatedBytes += 2;
        return const <String, Object?>{};
      }
      final out = <String, Object?>{};
      tracker.estimatedBytes += 2;
      if (value.length > tracker.budget.maxMapEntries) {
        tracker.truncated = true;
      }
      var count = 0;
      for (final entry in value.entries) {
        if (count >= tracker.budget.maxMapEntries || tracker.exhausted) {
          tracker.truncated = true;
          break;
        }
        final key = _boundString(entry.key.toString(), tracker);
        if (tracker.exhausted) {
          tracker.truncated = true;
          break;
        }
        out[key] = _boundValue(entry.value, tracker, depth: depth + 1);
        count++;
      }
      return Map<String, Object?>.unmodifiable(out);
    }
    return _boundString(value.toString(), tracker);
  }

  static String _boundString(String raw, _BudgetTracker tracker) {
    var text = raw;
    if (text.length > tracker.budget.maxStringLength) {
      text = _safeTruncateCodeUnits(text, tracker.budget.maxStringLength);
      tracker.truncated = true;
    }
    final remainingBytes =
        tracker.budget.maxSnapshotBytes - tracker.estimatedBytes - 2;
    if (remainingBytes <= 0) {
      if (text.isNotEmpty) tracker.truncated = true;
      tracker.estimatedBytes = tracker.budget.maxSnapshotBytes;
      return '';
    }
    if (_exceedsUtf8ByteLimit(text, remainingBytes)) {
      text = _sliceWithinUtf8Bytes(
        text,
        remainingBytes,
        preferNewlineBoundary: false,
      );
      tracker.truncated = true;
      tracker.estimatedBytes = tracker.budget.maxSnapshotBytes;
      return text;
    }
    final byteLen = text.length * 3 <= remainingBytes
        ? text.length
        : utf8.encode(text).length;
    tracker.estimatedBytes += byteLen + 2;
    return text;
  }

  static String _safeTruncateCodeUnits(String text, int maxCodeUnits) {
    if (text.length <= maxCodeUnits) return text;
    var cut = maxCodeUnits;
    if (cut > 0) {
      final last = text.codeUnitAt(cut - 1);
      // 避免劈断 UTF-16 高代理项
      if (last >= 0xD800 && last <= 0xDBFF) {
        cut--;
      }
    }
    return text.substring(0, cut);
  }
}

class _BudgetTracker {
  _BudgetTracker(this.budget);

  final UiToolDataBudget budget;
  int nodes = 0;
  int estimatedBytes = 0;
  bool truncated = false;

  bool get exhausted =>
      nodes >= budget.maxNodes || estimatedBytes >= budget.maxSnapshotBytes;
}

class _ExtractResult {
  const _ExtractResult({required this.data, this.error});

  final Object? data;
  final String? error;
}

class _CachedResolvedPayload {
  const _CachedResolvedPayload({
    required this.data,
    required this.recordCount,
    required this.truncated,
    this.error,
  });

  final Object? data;
  final int recordCount;
  final bool truncated;
  final String? error;
}
