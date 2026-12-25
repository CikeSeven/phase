import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_node_renderer.dart';

class _TableColumn {
  const _TableColumn({
    required this.key,
    required this.label,
    required this.numeric,
  });

  final String key;
  final String label;
  final bool numeric;
}

/// 数据表格（规范 03 / 05：本地筛选、列排序、分页、点击复制，并在窄屏或大字下自动退化为结构化列表）。
class UiDataTableWidget extends StatelessWidget {
  const UiDataTableWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildTable(context),
      controller: controller,
      node: node,
    );
  }

  Widget _buildTable(BuildContext context) {
    final qy = context.qy;
    final rawRows = controller.evalAttr(
      node.attr('rows') ?? node.attr('data') ?? node.attr('items'),
      extra: extraScope,
    );
    final emptyText = controller
        .evalString(node.attr('emptyText'), fallback: '暂无数据', extra: extraScope)
        .trim();
    if (rawRows is! List || rawRows.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
        decoration: BoxDecoration(
          color: qy.code,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        child: Text(
          emptyText.isEmpty ? '暂无数据' : emptyText,
          style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
        ),
      );
    }

    final rows = <Map<String, Object?>>[
      for (final item in rawRows)
        if (item is Map)
          {for (final e in item.entries) e.key.toString(): e.value}
        else if (item is List)
          {for (var i = 0; i < item.length; i++) 'c$i': item[i]},
    ];
    if (rows.isEmpty) return const SizedBox.shrink();

    final cols = _resolveColumns(rows);
    final pageSize = (node.literalNum('pageSize')?.toInt() ?? 8).clamp(3, 50);
    final showSearch =
        node.literalBool('searchable') ||
        node.literalBool('filterable') ||
        rows.length > 8;
    final sortable = node.literalBool('sortable', fallback: true);

    final filterQuery = controller.tableFilterOf(node.key).trim().toLowerCase();
    final sortCol = controller.tableSortColOf(node.key);
    final sortAsc = controller.tableSortAscOf(node.key);

    // 1. 本地筛选
    var filtered = rows;
    if (filterQuery.isNotEmpty) {
      filtered = [
        for (final row in rows)
          if (cols.any(
            (c) =>
                UiBlockController.formatValue(row[c.key])
                    .toLowerCase()
                    .contains(filterQuery),
          ))
            row,
      ];
    }

    // 2. 本地排序
    if (sortCol != null) {
      filtered = List<Map<String, Object?>>.of(filtered)
        ..sort((a, b) {
          final va = a[sortCol];
          final vb = b[sortCol];
          final na = va is num
              ? va.toDouble()
              : double.tryParse(va?.toString() ?? '');
          final nb = vb is num
              ? vb.toDouble()
              : double.tryParse(vb?.toString() ?? '');
          int cmp;
          if (na != null && nb != null) {
            cmp = na.compareTo(nb);
          } else {
            cmp = UiBlockController.formatValue(va)
                .compareTo(UiBlockController.formatValue(vb));
          }
          return sortAsc ? cmp : -cmp;
        });
    }

    // 3. 本地分页
    final totalPages = math.max(1, (filtered.length / pageSize).ceil());
    final page = controller.tablePageOf(node.key).clamp(0, totalPages - 1);
    final start = page * pageSize;
    final pageRows = filtered.sublist(
      start,
      math.min(filtered.length, start + pageSize),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final useCompactList =
            (constraints.maxWidth < 360 || textScale > 1.2) && cols.length > 3;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showSearch)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    onChanged: (v) => controller.setTableFilter(node.key, v),
                    style: TextStyle(fontSize: 13, color: qy.ink),
                    decoration: InputDecoration(
                      hintText: controller.evalString(
                        node.attr('filterPlaceholder'),
                        fallback: '筛选 ${rows.length} 条记录',
                        extra: extraScope,
                      ),
                      hintStyle: TextStyle(fontSize: 12, color: qy.ink2),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: QiaoyueIcon(
                          QiaoyueIcons.search,
                          size: 14,
                          color: qy.ink2,
                        ),
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 34,
                      ),
                      filled: true,
                      fillColor: qy.code,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: qy.line),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: qy.line),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: qy.ink),
                      ),
                    ),
                  ),
                ),
              ),
            if (pageRows.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  '无匹配记录',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: qy.ink2),
                ),
              )
            else if (useCompactList)
              _buildCompactCards(
                context,
                cols,
                pageRows,
                sortable,
                sortCol,
                sortAsc,
              )
            else
              _buildTableGrid(
                context,
                cols,
                pageRows,
                sortable,
                sortCol,
                sortAsc,
              ),
            if (totalPages > 1)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    Text(
                      '共 ${filtered.length} 条',
                      style: QiaoyueTypography.mono(
                        fontSize: 11,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                    const Spacer(),
                    _PageButton(
                      icon: QiaoyueIcons.chevronLeft,
                      enabled: page > 0,
                      onTap: () => controller.setTablePage(node.key, page - 1),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '${page + 1} / $totalPages',
                        style: QiaoyueTypography.mono(
                          fontSize: 11,
                          height: 16,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    _PageButton(
                      icon: QiaoyueIcons.chevronRight,
                      enabled: page + 1 < totalPages,
                      onTap: () => controller.setTablePage(node.key, page + 1),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTableGrid(
    BuildContext context,
    List<_TableColumn> cols,
    List<Map<String, Object?>> rows,
    bool sortable,
    String? sortCol,
    bool sortAsc,
  ) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: IntrinsicWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 表头
              Container(
                color: qy.code,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    for (final col in cols)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: sortable
                            ? () =>
                                  controller.toggleTableSort(node.key, col.key)
                            : null,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 76),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: col.numeric
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                col.label,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 16 / 11,
                                  fontWeight: FontWeight.w600,
                                  color: sortCol == col.key ? qy.ink : qy.ink2,
                                ),
                              ),
                              if (sortable && sortCol == col.key) ...[
                                const SizedBox(width: 3),
                                QiaoyueIcon(
                                  sortAsc
                                      ? QiaoyueIcons.arrowUp
                                      : QiaoyueIcons.arrowDown,
                                  size: 11,
                                  color: qy.ink,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              for (var i = 0; i < rows.length; i++) ...[
                const QiaoyueDashedDivider(),
                InkWell(
                  onTap: () => _copyRow(context, cols, rows[i]),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        for (final col in cols)
                          Container(
                            constraints: const BoxConstraints(
                              minWidth: 76,
                              maxWidth: 180,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            alignment: col.numeric
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Text(
                              UiBlockController.formatValue(rows[i][col.key]),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: col.numeric
                                  ? QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 17,
                                      color: qy.ink,
                                    )
                                  : TextStyle(
                                      fontSize: 12,
                                      height: 17 / 12,
                                      color: qy.ink,
                                    ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 窄屏 / 大字下退化为主列 + 次列键值对条目，零横向挤压。
  Widget _buildCompactCards(
    BuildContext context,
    List<_TableColumn> cols,
    List<Map<String, Object?>> rows,
    bool sortable,
    String? sortCol,
    bool sortAsc,
  ) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sortable)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final col in cols)
                  GestureDetector(
                    onTap: () => controller.toggleTableSort(node.key, col.key),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: sortCol == col.key ? qy.ink : qy.code,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: sortCol == col.key ? qy.ink : qy.line,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            col.label,
                            style: TextStyle(
                              fontSize: 11,
                              color: sortCol == col.key ? qy.onInkBtn : qy.ink2,
                            ),
                          ),
                          if (sortCol == col.key) ...[
                            const SizedBox(width: 3),
                            QiaoyueIcon(
                              sortAsc
                                  ? QiaoyueIcons.arrowUp
                                  : QiaoyueIcons.arrowDown,
                              size: 11,
                              color: qy.onInkBtn,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: qy.surface,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const QiaoyueDashedDivider(),
                InkWell(
                  onTap: () => _copyRow(context, cols, rows[i]),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          UiBlockController.formatValue(
                            rows[i][cols.first.key],
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            height: 19 / 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            for (final col in cols.skip(1))
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${col.label} ',
                                    style: TextStyle(
                                      fontSize: 11,
                                      height: 16 / 11,
                                      color: qy.ink2,
                                    ),
                                  ),
                                  Text(
                                    UiBlockController.formatValue(
                                      rows[i][col.key],
                                    ),
                                    style: col.numeric
                                        ? QiaoyueTypography.mono(
                                            fontSize: 11,
                                            height: 16,
                                            color: qy.ink,
                                          )
                                        : TextStyle(
                                            fontSize: 11,
                                            height: 16 / 11,
                                            color: qy.ink,
                                          ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  List<_TableColumn> _resolveColumns(List<Map<String, Object?>> rows) {
    final rawCols = controller.evalAttr(
      node.attr('columns'),
      extra: extraScope,
    );
    final cols = <_TableColumn>[];
    if (rawCols is List) {
      for (final item in rawCols) {
        if (item is String && item.trim().isNotEmpty) {
          final k = item.trim();
          cols.add(
            _TableColumn(key: k, label: k, numeric: _isNumericCol(rows, k)),
          );
        } else if (item is Map) {
          final k = (item['key'] ?? item['field'] ?? item['name'] ?? '')
              .toString();
          if (k.isNotEmpty) {
            cols.add(
              _TableColumn(
                key: k,
                label: (item['label'] ?? k).toString(),
                numeric: item['numeric'] == true || _isNumericCol(rows, k),
              ),
            );
          }
        }
      }
    } else if (rawCols is String && rawCols.trim().isNotEmpty) {
      for (final seg in rawCols.split(',')) {
        final k = seg.trim();
        if (k.isNotEmpty) {
          cols.add(
            _TableColumn(key: k, label: k, numeric: _isNumericCol(rows, k)),
          );
        }
      }
    }
    if (cols.isNotEmpty) return cols;
    return [
      for (final k in rows.first.keys)
        _TableColumn(key: k, label: k, numeric: _isNumericCol(rows, k)),
    ];
  }

  static bool _isNumericCol(List<Map<String, Object?>> rows, String key) {
    var checked = 0;
    for (final r in rows.take(6)) {
      final v = r[key];
      if (v == null || v.toString().trim().isEmpty) continue;
      checked++;
      if (v is! num && double.tryParse(v.toString().trim()) == null) {
        return false;
      }
    }
    return checked > 0;
  }

  void _copyRow(
    BuildContext context,
    List<_TableColumn> cols,
    Map<String, Object?> row,
  ) {
    final copyField = node.literalString('copyRowField')?.trim();
    final text =
        copyField != null && copyField.isNotEmpty && row.containsKey(copyField)
        ? UiBlockController.formatValue(row[copyField])
        : cols
              .map(
                (c) =>
                    '${c.label}: ${UiBlockController.formatValue(row[c.key])}',
              )
              .join(' · ');
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
        .showSnackBar(buildAppSnackBar(content: const Text('已复制当前行')));
  }
}

class _PageButton extends StatelessWidget {
  const _PageButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final QiaoyueIconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Material(
      color: enabled ? qy.code : qy.disBg,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Center(
            child: QiaoyueIcon(
              icon,
              size: 14,
              color: enabled ? qy.ink : qy.disFg,
            ),
          ),
        ),
      ),
    );
  }
}
