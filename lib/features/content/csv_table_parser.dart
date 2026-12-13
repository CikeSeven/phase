import 'dart:math' as math;

/// 结构化 CSV / TSV 表格解析结果。
class CsvTableData {
  const CsvTableData({
    required this.headers,
    required this.rows,
    required this.columnCount,
    required this.totalDataRows,
    required this.truncated,
  });

  final List<String> headers;
  final List<List<String>> rows;
  final int columnCount;

  /// 不含表头的数据总行数（含被上限截断的行）。
  final int totalDataRows;
  final bool truncated;

  bool get isEmpty => headers.isEmpty && rows.isEmpty;
}

/// 兼容 RFC 4180 的 CSV / TSV 轻量解析器。
///
/// 支持 UTF-8 BOM 剥离、双引号转义（`""`）、引号内逗号/制表符与跨行字段，
/// 并通过 [maxDataRows] 限制预览渲染行数以避免超大表格卡顿。
CsvTableData parseDelimitedTable(
  String raw, {
  String delimiter = ',',
  int maxDataRows = 500,
}) {
  final text = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
  if (text.trim().isEmpty) {
    return const CsvTableData(
      headers: [],
      rows: [],
      columnCount: 0,
      totalDataRows: 0,
      truncated: false,
    );
  }

  final sep = delimiter.codeUnitAt(0);
  const quote = 0x22; // "
  const cr = 0x0D;
  const lf = 0x0A;

  List<String>? headers;
  final dataRows = <List<String>>[];
  var totalDataRows = 0;
  var truncated = false;
  var columnCount = 0;

  var currentRow = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var atFieldStart = true;

  void finishRow() {
    currentRow.add(field.toString());
    field.clear();
    atFieldStart = true;

    // 跳过文件末尾因尾随换行产生的单个空行。
    final isEmptyLine = currentRow.length == 1 && currentRow.first.isEmpty;
    if (isEmptyLine) {
      currentRow = <String>[];
      return;
    }

    columnCount = math.max(columnCount, currentRow.length);
    if (headers == null) {
      headers = currentRow;
    } else {
      totalDataRows++;
      if (dataRows.length < maxDataRows) {
        dataRows.add(currentRow);
      } else {
        truncated = true;
      }
    }
    currentRow = <String>[];
  }

  final len = text.length;
  for (var i = 0; i < len; i++) {
    final c = text.codeUnitAt(i);
    if (inQuotes) {
      if (c == quote) {
        if (i + 1 < len && text.codeUnitAt(i + 1) == quote) {
          field.writeCharCode(quote);
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field.writeCharCode(c);
      }
      continue;
    }

    if (atFieldStart && c == quote) {
      inQuotes = true;
      atFieldStart = false;
      continue;
    }

    if (c == sep) {
      currentRow.add(field.toString());
      field.clear();
      atFieldStart = true;
      continue;
    }

    if (c == cr || c == lf) {
      if (c == cr && i + 1 < len && text.codeUnitAt(i + 1) == lf) {
        i++;
      }
      finishRow();
      continue;
    }

    field.writeCharCode(c);
    atFieldStart = false;
  }

  if (field.isNotEmpty || currentRow.isNotEmpty) {
    finishRow();
  }

  final resolvedHeaders = headers ?? const <String>[];
  if (columnCount == 0 && resolvedHeaders.isNotEmpty) {
    columnCount = resolvedHeaders.length;
  }

  return CsvTableData(
    headers: resolvedHeaders,
    rows: dataRows,
    columnCount: columnCount,
    totalDataRows: totalDataRows,
    truncated: truncated,
  );
}
