import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_expansion.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';
import 'ui_layout_widgets.dart';
import 'ui_node_renderer.dart';

/// 复合控件渲染器：`Accordion`/`Collapsible`、`Tabs`、`Carousel`、
/// `DatePicker`/`DateRangePicker`、`Tooltip`、`Popover`。
class UiCompositeNodeWidget extends StatelessWidget {
  const UiCompositeNodeWidget({
    required this.node,
    required this.controller,
    required this.buildChild,
    this.readOnly = false,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final UiNodeChildBuilder buildChild;
  final bool readOnly;
  final Map<String, Object?> extraScope;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildComposite(context),
      controller: controller,
      node: node,
    );
  }

  Widget _buildComposite(BuildContext context) {
    switch (node.type) {
      case 'Accordion' || 'Collapsible':
        return _buildAccordion(context);
      case 'Tabs':
        return _buildTabs(context);
      case 'Carousel':
        return _UiCarouselWidget(node: node, buildChild: buildChild);
      case 'DatePicker' || 'DateRangePicker':
        final disabled =
            readOnly ||
            controller.submitted ||
            controller.evalBool(node.attr('disabled'), extra: extraScope);
        return _UiCalendarPickerWidget(
          node: node,
          controller: controller,
          isRange: node.type == 'DateRangePicker' || node.literalBool('range'),
          readOnly: disabled,
          extraScope: extraScope,
        );
      case 'Tooltip' || 'Popover':
        return _UiPopoverWidget(
          node: node,
          controller: controller,
          buildChild: buildChild,
          extraScope: extraScope,
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildAccordion(BuildContext context) {
    final qy = context.qy;
    final rawItems = controller.evalAttr(node.attr('items'), extra: extraScope);
    if (node.type == 'Accordion' && rawItems is List && rawItems.isNotEmpty) {
      final sections = <({String title, String summary, String content})>[];
      for (var i = 0; i < rawItems.length; i++) {
        final item = rawItems[i];
        if (item is Map) {
          sections.add((
            title: (item['title'] ?? item['label'] ?? '项目 ${i + 1}').toString(),
            summary: (item['summary'] ?? '').toString(),
            content: (item['content'] ?? item['body'] ?? item['text'] ?? '')
                .toString(),
          ));
        }
      }
      if (sections.isNotEmpty) {
        final defaultOpen =
            node.literalBool('defaultOpen') || node.literalBool('expanded');
        final multiple = controller.evalBool(
          node.attr('multiple'),
          fallback: true,
          extra: extraScope,
        );
        return Container(
          decoration: BoxDecoration(
            color: qy.bg,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < sections.length; i++) ...[
                if (i > 0) const QiaoyueDashedDivider(),
                Builder(
                  builder: (context) {
                    final secKey = '${node.key}#item_$i';
                    final open = controller.accordionOpenOf(
                      secKey,
                      fallback: defaultOpen && i == 0,
                    );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InkWell(
                          onTap: () {
                            if (!multiple && !open) {
                              for (var j = 0; j < sections.length; j++) {
                                final otherKey = '${node.key}#item_$j';
                                if (j != i &&
                                    controller.accordionOpenOf(
                                      otherKey,
                                      fallback: defaultOpen && j == 0,
                                    )) {
                                  controller.toggleAccordion(
                                    otherKey,
                                    fallback: defaultOpen && j == 0,
                                  );
                                }
                              }
                            }
                            controller.toggleAccordion(
                              secKey,
                              fallback: defaultOpen && i == 0,
                            );
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  AppExpansionArrow(
                                    expanded: open,
                                    color: qy.ink2,
                                    size: 15,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      sections[i].title,
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 18 / 13,
                                        fontWeight: FontWeight.w600,
                                        color: qy.ink,
                                      ),
                                    ),
                                  ),
                                  if (sections[i].summary.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      sections[i].summary,
                                      style: QiaoyueTypography.mono(
                                        fontSize: 11,
                                        height: 16,
                                        color: qy.ink2,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                        AppExpansionBody(
                          expanded: open,
                          builder: (context) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const QiaoyueDashedDivider(),
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  sections[i].content,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 20 / 13,
                                    color: qy.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
        );
      }
    }

    final title = controller.evalString(
      node.attr('title') ?? node.attr('label'),
      fallback: '详情',
      extra: extraScope,
    );
    final summary = controller.evalString(
      node.attr('summary'),
      extra: extraScope,
    );
    final defaultOpen =
        node.literalBool('defaultOpen') || node.literalBool('expanded');
    final open = controller.accordionOpenOf(node.key, fallback: defaultOpen);
    final visibleChildren = UiNodeRenderer.expandChildren(
      node.children,
      controller,
      extraScope: extraScope,
    );

    return Container(
      decoration: BoxDecoration(
        color: qy.bg,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () =>
                controller.toggleAccordion(node.key, fallback: defaultOpen),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    AppExpansionArrow(expanded: open, color: qy.ink2, size: 15),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    if (summary.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        summary,
                        style: QiaoyueTypography.mono(
                          fontSize: 11,
                          height: 16,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          AppExpansionBody(
            expanded: open,
            builder: (context) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const QiaoyueDashedDivider(),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < visibleChildren.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        buildChild(visibleChildren[i]),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabs(BuildContext context) {
    final tabs = [
      for (final c in node.children)
        if (c.type == 'Tab' &&
            UiNodeRenderer.isNodeVisible(c, controller, extraScope: extraScope))
          c,
    ];
    if (tabs.isEmpty) return const SizedBox.shrink();

    final defaultTab = controller
        .evalString(node.attr('defaultTab'), extra: extraScope)
        .trim();
    var defaultIdx = 0;
    if (defaultTab.isNotEmpty) {
      final matchedDefault = tabs.indexWhere(
        (t) =>
            (t.literalString('value') ?? t.literalString('label')) ==
            defaultTab,
      );
      if (matchedDefault >= 0) {
        defaultIdx = matchedDefault;
      } else {
        final parsedIdx = int.tryParse(defaultTab);
        if (parsedIdx != null && parsedIdx >= 0 && parsedIdx < tabs.length) {
          defaultIdx = parsedIdx;
        }
      }
    }

    final bind = node.literalString('bind');
    int activeIdx = controller.tabIndexOf(node.key, fallback: defaultIdx);
    if (bind != null && bind.isNotEmpty) {
      final boundVal = controller.values[bind]?.toString();
      final match = tabs.indexWhere(
        (t) =>
            (t.literalString('value') ?? t.literalString('label')) == boundVal,
      );
      if (match >= 0) activeIdx = match;
    }
    activeIdx = activeIdx.clamp(0, tabs.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        QiaoyueSegmentedControl<int>(
          value: activeIdx,
          height: 38,
          options: [
            for (var i = 0; i < tabs.length; i++)
              (
                value: i,
                label: controller.evalString(
                  tabs[i].attr('label') ?? tabs[i].attr('title'),
                  fallback: '标签 ${i + 1}',
                  extra: extraScope,
                ),
              ),
          ],
          onChanged: (idx) {
            controller.setTabIndex(node.key, idx);
            if (bind != null && bind.isNotEmpty) {
              final val =
                  tabs[idx].literalString('value') ??
                  tabs[idx].literalString('label') ??
                  idx.toString();
              controller.setField(bind, val);
            }
          },
        ),
        const SizedBox(height: 12),
        // IndexedStack 保留各标签页内部局部态
        IndexedStack(
          index: activeIdx,
          children: [
            for (final tab in tabs)
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < tab.children.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    buildChild(tab.children[i]),
                  ],
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _UiCarouselWidget extends StatefulWidget {
  const _UiCarouselWidget({required this.node, required this.buildChild});

  final UiNode node;
  final UiNodeChildBuilder buildChild;

  @override
  State<_UiCarouselWidget> createState() => _UiCarouselWidgetState();
}

class _UiCarouselWidgetState extends State<_UiCarouselWidget> {
  late final PageController _pageCtrl = PageController(viewportFraction: 0.88);
  int _page = 0;

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final items = widget.node.children;
    if (items.isEmpty) return const SizedBox.shrink();
    final height = (widget.node.literalNum('height') ?? 180).clamp(
      110.0,
      360.0,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: height,
          child: PageView.builder(
            controller: _pageCtrl,
            itemCount: items.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (context, index) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: widget.buildChild(items[index]),
            ),
          ),
        ),
        if (items.length > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: '上一项',
                visualDensity: VisualDensity.compact,
                icon: QiaoyueIcon(
                  QiaoyueIcons.chevronLeft,
                  size: 15,
                  color: _page > 0 ? qy.ink : qy.disFg,
                ),
                onPressed: _page > 0
                    ? () => _pageCtrl.previousPage(
                        duration: AppMotion.reduce(context)
                            ? Duration.zero
                            : AppMotion.snapDuration,
                        curve: AppMotion.snapCurve,
                      )
                    : null,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: _page == i ? 14 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: _page == i ? qy.ink : qy.outline,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
              IconButton(
                tooltip: '下一项',
                visualDensity: VisualDensity.compact,
                icon: QiaoyueIcon(
                  QiaoyueIcons.chevronRight,
                  size: 15,
                  color: _page + 1 < items.length ? qy.ink : qy.disFg,
                ),
                onPressed: _page + 1 < items.length
                    ? () => _pageCtrl.nextPage(
                        duration: AppMotion.reduce(context)
                            ? Duration.zero
                            : AppMotion.snapDuration,
                        curve: AppMotion.snapCurve,
                      )
                    : null,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _UiCalendarPickerWidget extends StatefulWidget {
  const _UiCalendarPickerWidget({
    required this.node,
    required this.controller,
    required this.isRange,
    required this.readOnly,
    required this.extraScope,
  });

  final UiNode node;
  final UiBlockController controller;
  final bool isRange;
  final bool readOnly;
  final Map<String, Object?> extraScope;

  @override
  State<_UiCalendarPickerWidget> createState() =>
      _UiCalendarPickerWidgetState();
}

class _UiCalendarPickerWidgetState extends State<_UiCalendarPickerWidget> {
  late DateTime _month;

  @override
  void initState() {
    super.initState();
    final explicitYear = widget.node.literalNum('year')?.round();
    final explicitMonth = widget.node.literalNum('month')?.round();
    final initial = _readSelected().start ?? DateTime.now();
    _month = DateTime(
      explicitYear ?? initial.year,
      explicitMonth?.clamp(1, 12) ?? initial.month,
    );
  }

  DateTime? _minDate() => _parseDate(
    widget.controller.evalString(
      widget.node.attr('minDate'),
      extra: widget.extraScope,
    ),
  );

  DateTime? _maxDate() => _parseDate(
    widget.controller.evalString(
      widget.node.attr('maxDate'),
      extra: widget.extraScope,
    ),
  );

  bool _isOutOfBounds(DateTime dt, DateTime? minDate, DateTime? maxDate) {
    if (minDate != null && dt.isBefore(minDate)) return true;
    if (maxDate != null && dt.isAfter(maxDate)) return true;
    return false;
  }

  ({DateTime? start, DateTime? end}) _readSelected() {
    if (widget.isRange) {
      final startBind =
          widget.node.literalString('bindStart') ??
          widget.node.literalString('startBind');
      final endBind =
          widget.node.literalString('bindEnd') ??
          widget.node.literalString('endBind');
      if (startBind != null && endBind != null) {
        return (
          start: _parseDate(widget.controller.values[startBind]),
          end: _parseDate(widget.controller.values[endBind]),
        );
      }
      final bind = widget.node.literalString('bind') ?? '';
      final val = widget.controller.values[bind];
      if (val is List && val.isNotEmpty) {
        return (
          start: _parseDate(val.first),
          end: val.length > 1 ? _parseDate(val[1]) : null,
        );
      }
      if (val is String && val.contains('~')) {
        final parts = val.split('~');
        return (
          start: _parseDate(parts[0].trim()),
          end: parts.length > 1 ? _parseDate(parts[1].trim()) : null,
        );
      }
      return (start: _parseDate(val), end: null);
    }
    final bind = widget.node.literalString('bind') ?? '';
    return (start: _parseDate(widget.controller.values[bind]), end: null);
  }

  void _selectDay(DateTime day) {
    if (widget.readOnly) return;
    final iso = _isoDate(day);
    if (!widget.isRange) {
      final bind = widget.node.literalString('bind') ?? '';
      if (bind.isNotEmpty) widget.controller.setField(bind, iso);
      return;
    }

    final cur = _readSelected();
    DateTime nextStart;
    DateTime? nextEnd;
    if (cur.start == null || cur.end != null || day.isBefore(cur.start!)) {
      nextStart = day;
      nextEnd = null;
    } else if (day.isAtSameMomentAs(cur.start!)) {
      nextStart = day;
      nextEnd = day;
    } else {
      nextStart = cur.start!;
      nextEnd = day;
    }

    final startBind =
        widget.node.literalString('bindStart') ??
        widget.node.literalString('startBind');
    final endBind =
        widget.node.literalString('bindEnd') ??
        widget.node.literalString('endBind');
    if (startBind != null && endBind != null) {
      widget.controller.setField(startBind, _isoDate(nextStart));
      widget.controller.setField(
        endBind,
        nextEnd == null ? '' : _isoDate(nextEnd),
      );
      return;
    }
    final bind = widget.node.literalString('bind') ?? '';
    if (bind.isNotEmpty) {
      widget.controller.setField(
        bind,
        nextEnd == null
            ? [_isoDate(nextStart)]
            : [_isoDate(nextStart), _isoDate(nextEnd)],
      );
    }
  }

  static DateTime? _parseDate(Object? raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    final dt = DateTime.tryParse(s);
    return dt == null ? null : DateTime(dt.year, dt.month, dt.day);
  }

  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _shortDate(DateTime d) => '${d.month}月${d.day}日';

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final label = widget.controller.evalString(
      widget.node.attr('label'),
      extra: widget.extraScope,
    );
    final requiredField = widget.node.literalBool('required');
    final primaryBind = widget.isRange
        ? (widget.node.literalString('bindStart') ??
              widget.node.literalString('startBind') ??
              widget.node.literalString('bind') ??
              '')
        : (widget.node.literalString('bind') ?? '');
    if (primaryBind.isNotEmpty && requiredField) {
      widget.controller.registerValidationRule(
        UiFieldValidationRule(
          name: primaryBind,
          label: label,
          requiredField: true,
        ),
      );
    }
    final err = primaryBind.isEmpty
        ? null
        : widget.controller.fieldErrors[primaryBind];
    final minDate = _minDate();
    final maxDate = _maxDate();
    final sel = _readSelected();
    final firstDay = DateTime(_month.year, _month.month, 1);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leadingBlanks = (firstDay.weekday - 1) % 7; // 周一起始
    final totalCells = leadingBlanks + daysInMonth;
    final rowCount = (totalCells / 7).ceil();

    String rangeSummary = '';
    if (sel.start != null && sel.end != null) {
      final nights = math.max(0, sel.end!.difference(sel.start!).inDays);
      rangeSummary =
          '${_shortDate(sel.start!)} – ${_shortDate(sel.end!)} · 共 $nights 晚';
    } else if (sel.start != null) {
      rangeSummary = _shortDate(sel.start!);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty || rangeSummary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                if (label.isNotEmpty)
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 13,
                              height: 18 / 13,
                              fontWeight: FontWeight.w500,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                        if (requiredField) ...[
                          const SizedBox(width: 3),
                          Text(
                            '*',
                            style: TextStyle(
                              fontSize: 13,
                              height: 18 / 13,
                              fontWeight: FontWeight.w600,
                              color: qy.accent,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (rangeSummary.isNotEmpty)
                  Text(
                    rangeSummary,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: qy.bg,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: err != null ? qy.errBorder : qy.line),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: '上个月',
                    visualDensity: VisualDensity.compact,
                    icon: QiaoyueIcon(
                      QiaoyueIcons.chevronLeft,
                      size: 15,
                      color: qy.ink2,
                    ),
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month - 1),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${_month.year} 年 ${_month.month} 月',
                      textAlign: TextAlign.center,
                      style: QiaoyueTypography.mono(
                        fontSize: 13,
                        height: 18,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '下个月',
                    visualDensity: VisualDensity.compact,
                    icon: QiaoyueIcon(
                      QiaoyueIcons.chevronRight,
                      size: 15,
                      color: qy.ink2,
                    ),
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month + 1),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  for (final wd in const ['一', '二', '三', '四', '五', '六', '日'])
                    Expanded(
                      child: Center(
                        child: Text(
                          wd,
                          style: TextStyle(
                            fontSize: 11,
                            height: 16 / 11,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              for (var r = 0; r < rowCount; r++)
                Row(
                  children: [
                    for (var c = 0; c < 7; c++)
                      Expanded(
                        child: _buildCell(
                          qy,
                          r * 7 + c - leadingBlanks + 1,
                          daysInMonth,
                          sel,
                          minDate,
                          maxDate,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              err,
              style: TextStyle(fontSize: 12, height: 16 / 12, color: qy.err),
            ),
          ),
      ],
    );
  }

  Widget _buildCell(
    QiaoyueColors qy,
    int dayNum,
    int daysInMonth,
    ({DateTime? start, DateTime? end}) sel,
    DateTime? minDate,
    DateTime? maxDate,
  ) {
    if (dayNum < 1 || dayNum > daysInMonth) {
      return const SizedBox(height: 34);
    }
    final dt = DateTime(_month.year, _month.month, dayNum);
    final disabledDay = widget.readOnly || _isOutOfBounds(dt, minDate, maxDate);
    final isStart = sel.start != null && dt.isAtSameMomentAs(sel.start!);
    final isEnd = sel.end != null && dt.isAtSameMomentAs(sel.end!);
    final inRange =
        sel.start != null &&
        sel.end != null &&
        dt.isAfter(sel.start!) &&
        dt.isBefore(sel.end!);

    final bg = isStart || isEnd
        ? qy.ink
        : (inRange ? qy.sel : Colors.transparent);
    final fg = isStart || isEnd
        ? qy.onInkBtn
        : (disabledDay ? qy.disFg : qy.ink);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: disabledDay ? null : () => _selectDay(dt),
      child: Container(
        height: 34,
        margin: const EdgeInsets.all(1),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
        ),
        alignment: Alignment.center,
        child: Text(
          '$dayNum',
          style: QiaoyueTypography.mono(
            fontSize: 12,
            height: 16,
            fontWeight: isStart || isEnd ? FontWeight.w600 : FontWeight.w400,
            color: fg,
          ),
        ),
      ),
    );
  }
}

class _UiPopoverWidget extends StatefulWidget {
  const _UiPopoverWidget({
    required this.node,
    required this.controller,
    required this.buildChild,
    required this.extraScope,
  });

  final UiNode node;
  final UiBlockController controller;
  final UiNodeChildBuilder buildChild;
  final Map<String, Object?> extraScope;

  @override
  State<_UiPopoverWidget> createState() => _UiPopoverWidgetState();
}

class _UiPopoverWidgetState extends State<_UiPopoverWidget> {
  final _menuCtrl = MenuController();

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final trigger = widget.controller.evalString(
      widget.node.attr('label') ?? widget.node.attr('trigger'),
      fallback: '说明',
      extra: widget.extraScope,
    );
    final title = widget.controller
        .evalString(widget.node.attr('title'), extra: widget.extraScope)
        .trim();
    final content = widget.controller.evalString(
      widget.node.attr('tip') ??
          widget.node.attr('content') ??
          widget.node.attr('text'),
      fallback: widget.node.textContent ?? '',
      extra: widget.extraScope,
    );
    final iconName = widget.controller
        .evalString(widget.node.attr('icon'), extra: widget.extraScope)
        .trim();
    final iconData = iconName.isEmpty
        ? QiaoyueIcons.note
        : UiIconResolver.resolve(iconName);

    return AppMenuAnchor(
      controller: _menuCtrl,
      menuChildren: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title.isNotEmpty) ...[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                if (widget.node.children.isNotEmpty)
                  for (final c in widget.node.children) widget.buildChild(c)
                else
                  Text(
                    content,
                    style: TextStyle(
                      fontSize: 13,
                      height: 19 / 13,
                      color: qy.ink,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
      builder: (context, menuController, _) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => menuController.isOpen
            ? menuController.close()
            : menuController.open(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              QiaoyueIcon(iconData, size: 14, color: qy.ink2),
              const SizedBox(width: 4),
              Text(
                trigger,
                style: TextStyle(
                  fontSize: 12,
                  height: 17 / 12,
                  color: qy.ink2,
                  decoration: TextDecoration.underline,
                  decorationColor: qy.dashed,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
