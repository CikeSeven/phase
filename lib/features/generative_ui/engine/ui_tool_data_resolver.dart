import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import 'ui_limits.dart';

/// 结构化工具结果数据绑定解析器（对齐 Issue #43 §4.2 与设计稿场景 ⑥ / ⑥b）。
///
/// 仅解析当前分支上已授权且已成功的 [ToolCallRecord]，保证来源准确、数据与代码分离；
/// 越权或失效引用返回结构化错误快照，不抛未捕获异常。
abstract final class UiToolDataResolver {
  /// 为 [doc.dataSources] 批量解析只读数据快照。
  ///
  /// [branchToolCalls] 必须仅包含当前会话当前分支上的工具调用记录。
  static Map<String, UiDataSnapshot> resolveAll({
    required UiDocument doc,
    required Map<String, ToolCallRecord> branchToolCalls,
    Map<String, UiDataSnapshot> existingSnapshots = const {},
    DateTime? now,
  }) {
    final result = <String, UiDataSnapshot>{};
    final timestamp = now ?? DateTime.now();

    for (final decl in doc.dataSources) {
      // 历史回放默认优先沿用已持久化的只读快照，保持可重现性
      final cached = existingSnapshots[decl.name];
      if (cached != null && cached.error == null) {
        result[decl.name] = cached;
        continue;
      }
      result[decl.name] = resolveOne(
        decl: decl,
        branchToolCalls: branchToolCalls,
        now: timestamp,
      );
    }
    return result;
  }

  /// 解析单个 `<data>` 声明。
  static UiDataSnapshot resolveOne({
    required UiDataDecl decl,
    required Map<String, ToolCallRecord> branchToolCalls,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final record = _locateRecord(decl.source, branchToolCalls);
    if (record == null) {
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

    final parsed = _extractStructuredData(record);
    final selected = decl.field != null && decl.field!.isNotEmpty
        ? _readFieldPath(parsed, decl.field!)
        : parsed;
    final bounded = _boundCollection(selected);
    final count = bounded is List
        ? bounded.length
        : (bounded is Map ? bounded.length : (bounded == null ? 0 : 1));

    return UiDataSnapshot(
      name: decl.name,
      sourceId: record.id,
      toolName: record.toolName,
      sourceLabel: _sourceLabel(record),
      capturedAt: record.finishedAt ?? timestamp,
      recordCount: count,
      data: bounded,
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
    // 3. 退回按工具名取最近一次成功调用
    return _latestMatching(branchToolCalls.values, toolName: rawId);
  }

  static ToolCallRecord? _latestMatching(
    Iterable<ToolCallRecord> records, {
    required String toolName,
    String? hint,
  }) {
    ToolCallRecord? best;
    for (final rec in records) {
      if (rec.status != ToolCallStatus.succeeded) continue;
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
      if (best == null || rec.createdAt.isAfter(best.createdAt)) {
        best = rec;
      }
    }
    return best;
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

  static Object? _extractStructuredData(ToolCallRecord record) {
    final raw = (record.result ?? '').trim();
    if (raw.isEmpty) return const <Object?>[];

    // 1. JSON 对象或数组
    if ((raw.startsWith('{') && raw.endsWith('}')) ||
        (raw.startsWith('[') && raw.endsWith(']'))) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          // 常见包装字段解包（例如 read_file 的 `text` 或扩展工具的 `content` 回执）
          final innerRaw = decoded['text'] ?? decoded['content'];
          if (innerRaw is String) {
            final inner = innerRaw.trim();
            if ((inner.startsWith('{') && inner.endsWith('}')) ||
                (inner.startsWith('[') && inner.endsWith(']'))) {
              try {
                return jsonDecode(inner);
              } on FormatException {
                // 回退按 CSV 解析
              }
            }
            final csv = _tryParseCsv(inner);
            if (csv != null) return csv;
          }
          return decoded;
        }
        return decoded;
      } on FormatException {
        // 继续按 CSV 或纯文本行解析
      }
    }

    // 2. CSV / TSV 自动解析（典型场景：read_file 读取 .csv）
    final csv = _tryParseCsv(raw);
    if (csv != null) return csv;

    // 3. 按行拆分为结构化列表
    final lines = const LineSplitter()
        .convert(raw)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .take(UiResourceLimits.maxCollectionItems)
        .toList();
    return [
      for (var i = 0; i < lines.length; i++) {'index': i + 1, 'text': lines[i]},
    ];
  }

  static List<Map<String, Object?>>? _tryParseCsv(String raw) {
    final lines = const LineSplitter()
        .convert(raw)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;
    final delimiter = lines.first.contains('\t') && !lines.first.contains(',')
        ? '\t'
        : ',';
    final headers = _splitCsvLine(lines.first, delimiter);
    if (headers.length < 2) return null;

    final rows = <Map<String, Object?>>[];
    final limit = lines.length.clamp(
      0,
      UiResourceLimits.maxCollectionItems + 1,
    );
    for (var i = 1; i < limit; i++) {
      final cols = _splitCsvLine(lines[i], delimiter);
      if (cols.length < 2) continue;
      final row = <String, Object?>{};
      for (var c = 0; c < headers.length; c++) {
        final key = headers[c];
        final cell = c < cols.length ? cols[c] : '';
        final numVal = double.tryParse(cell);
        row[key] = numVal ?? cell;
      }
      rows.add(row);
    }
    return rows.isEmpty ? null : rows;
  }

  static List<String> _splitCsvLine(String line, String delimiter) {
    final result = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (!inQuotes && ch == delimiter) {
        result.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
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

  static Object? _boundCollection(Object? data) {
    if (data is List && data.length > UiResourceLimits.maxCollectionItems) {
      return data.sublist(0, UiResourceLimits.maxCollectionItems);
    }
    return data;
  }
}
