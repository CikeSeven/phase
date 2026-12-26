/// 巧月「查阅」详情底板：直出选中查阅项的结构化面板，并支持在底板内切换同组其余查阅项。
///
/// 输入：同组查阅列表 [items]、初始点击索引 [initialIndex] 与会话附件映射 [attachments]。
/// 输出：遵循巧月 [AppSheet] 规范的底部详情面板——顶部直接展示当前工具标题与目标摘要、
/// 同组多项时提供可自动滚入视野的横向切换片、主体省略可折叠工具头并以大视口直接渲染
/// [ToolCard] 对应的巧月专属结构化面板。
/// 副作用：无业务写副作用；点击面板内复制或附件预览时仅触发剪贴板与独立预览路由。
library;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../../data/models/tool_call_record.dart';
import '../tools/application_tool_display.dart';
import '../tools/media_generation_presentation.dart';
import '../tools/resolved_tool_card.dart';
import '../tools/tool_card.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_memory_history_panel.dart';
import '../tools/tool_presentation.dart';
import 'tool_artifact_viewer.dart';
import 'turn_choreography.dart';

/// 弹出巧月「查阅」详情底板，直接展示 [initialIndex] 对应项的展开内容。
Future<void> showInspectClusterDetailSheet({
  required BuildContext context,
  required List<InspectClusterItem> items,
  required int initialIndex,
  required Map<String, Attachment> attachments,
}) {
  final entries = <_InspectSheetEntry>[];
  var mappedInitialIndex = 0;
  for (var i = 0; i < items.length; i++) {
    final record = items[i].record;
    if (record == null) continue;
    if (i == initialIndex) {
      mappedInitialIndex = entries.length;
    }
    entries.add(
      _InspectSheetEntry(
        ordinal: (i + 1).toString().padLeft(2, '0'),
        item: items[i],
        record: record,
      ),
    );
  }
  if (entries.isEmpty) return Future<void>.value();

  return showAppOptionSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _InspectClusterDetailSheet(
      entries: entries,
      initialIndex: mappedInitialIndex,
      attachments: attachments,
    ),
  );
}

class _InspectSheetEntry {
  const _InspectSheetEntry({
    required this.ordinal,
    required this.item,
    required this.record,
  });

  final String ordinal;
  final InspectClusterItem item;
  final ToolCallRecord record;
}

/// 查阅聚合组详情底板：顶部标题 + 同组横向切换片 + 直出展开态结构化工具面板。
class _InspectClusterDetailSheet extends StatefulWidget {
  const _InspectClusterDetailSheet({
    required this.entries,
    required this.initialIndex,
    required this.attachments,
  });

  final List<_InspectSheetEntry> entries;
  final int initialIndex;
  final Map<String, Attachment> attachments;

  @override
  State<_InspectClusterDetailSheet> createState() =>
      _InspectClusterDetailSheetState();
}

class _InspectClusterDetailSheetState
    extends State<_InspectClusterDetailSheet> {
  late int _selectedIndex = widget.initialIndex.clamp(
    0,
    widget.entries.length - 1,
  );
  late final List<GlobalKey> _chipKeys = List<GlobalKey>.generate(
    widget.entries.length,
    (_) => GlobalKey(),
  );

  @override
  void initState() {
    super.initState();
    if (widget.entries.length > 1) {
      // 首次打开若初始项偏后，首帧后立即定位到该切换片，避免用户看不到当前高亮项。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollChipIntoView(_selectedIndex, animate: false);
      });
    }
  }

  void _selectIndex(int index) {
    if (index == _selectedIndex ||
        index < 0 ||
        index >= widget.entries.length) {
      return;
    }
    setState(() => _selectedIndex = index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollChipIntoView(index, animate: true);
    });
  }

  void _scrollChipIntoView(int index, {required bool animate}) {
    final ctx = _chipKeys[index].currentContext;
    if (ctx == null) return;
    final reduced = AppMotion.reduce(context);
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.5,
      duration: animate && !reduced ? AppMotion.snapDuration : Duration.zero,
      curve: AppMotion.snapCurve,
    );
  }

  static String? _buildSubtitle(_InspectSheetEntry entry) {
    final record = entry.record;
    final title = ToolCallDisplay.title(record);
    final rawPrimary =
        ToolCallDisplay.description(record) ?? ToolCallDisplay.detail(record);
    final primary = rawPrimary?.trim();
    final metric = entry.item.metric?.trim();
    final parts = <String>[
      if (primary != null && primary.isNotEmpty && primary != title) primary,
      if (metric != null && metric.isNotEmpty) metric,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _chipLabel(_InspectSheetEntry entry) {
    final raw = entry.item.shortTarget.trim().isNotEmpty
        ? entry.item.shortTarget.trim()
        : entry.item.label.trim();
    if (isMemoryHistoryToolName(entry.record.toolName)) {
      final redacted = redactMemoryHistoryText(raw).trim();
      return redacted.isEmpty ? ToolCallDisplay.title(entry.record) : redacted;
    }
    return raw.isEmpty ? ToolCallDisplay.title(entry.record) : raw;
  }

  Widget _buildSwitcherStrip(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final colorDuration = reduced ? Duration.zero : AppMotion.colorTransition;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.m),
      child: SingleChildScrollView(
        key: const ValueKey('inspect-sheet-switcher'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.l),
        child: Row(
          children: [
            for (var i = 0; i < widget.entries.length; i++) ...[
              if (i > 0) const SizedBox(width: AppSpacing.s),
              _buildChip(
                entry: widget.entries[i],
                index: i,
                selected: i == _selectedIndex,
                qy: qy,
                colorDuration: colorDuration,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildChip({
    required _InspectSheetEntry entry,
    required int index,
    required bool selected,
    required QiaoyueColors qy,
    required Duration colorDuration,
  }) {
    final label = _chipLabel(entry);
    final fg = selected ? qy.ink : qy.ink2;

    return Semantics(
      key: _chipKeys[index],
      selected: selected,
      button: true,
      label: '${entry.ordinal} ${entry.item.label}',
      child: AnimatedContainer(
        duration: colorDuration,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? qy.track : Colors.transparent,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: selected ? qy.ink : qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('inspect-sheet-chip-${entry.item.toolCallId}'),
            onTap: () => _selectIndex(index),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36, minWidth: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.ordinal,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 18,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected ? qy.ink : qy.ink2,
                      ),
                    ),
                    const SizedBox(width: 6),
                    ExcludeSemantics(
                      child: QiaoyueIcon(
                        ToolPresentation.icon(entry.item.toolName),
                        size: 14,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 168),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 18 / 12.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDetailPanel(
    BuildContext context,
    ToolCallRecord record,
    double maxPanelHeight,
  ) {
    final artifacts = [
      for (final id in record.artifacts)
        if (widget.attachments[id] != null) widget.attachments[id]!,
    ];
    void openArtifact(Attachment a) => showToolArtifact(context, a);
    void openImage(Attachment a, Object tag) =>
        showToolArtifact(context, a, heroTag: tag);
    void openGallery(
      List<Attachment> images,
      int index,
      MediaGenerationViewModel? vm,
    ) => showToolArtifactGallery(
      context,
      images,
      initialIndex: index,
      viewModel: vm,
    );

    final needsAppName =
        ApplicationToolDisplay.supports(record) &&
        ApplicationToolDisplay(record).packageName != null;
    if (needsAppName) {
      return ResolvedToolCard(
        key: ValueKey('inspect-sheet-panel-${record.id}'),
        record: record,
        bodyOnly: true,
        maxPanelHeight: maxPanelHeight,
        artifacts: artifacts,
        conversationAttachments: widget.attachments,
        onOpenArtifact: openArtifact,
        onOpenImage: openImage,
        onOpenGallery: openGallery,
      );
    }
    return ToolCard(
      key: ValueKey('inspect-sheet-panel-${record.id}'),
      record: record,
      bodyOnly: true,
      maxPanelHeight: maxPanelHeight,
      artifacts: artifacts,
      conversationAttachments: widget.attachments,
      onOpenArtifact: openArtifact,
      onOpenImage: openImage,
      onOpenGallery: openGallery,
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entry = widget.entries[_selectedIndex];
    final record = entry.record;
    final showMultiControls = widget.entries.length > 1;
    final counter =
        '${(_selectedIndex + 1).toString().padLeft(2, '0')} / '
        '${widget.entries.length.toString().padLeft(2, '0')}';

    return AppSheet(
      key: const ValueKey('inspect-cluster-detail-sheet'),
      title: ToolCallDisplay.title(record),
      subtitle: _buildSubtitle(entry),
      titleTrailing: showMultiControls
          ? Text(
              counter,
              key: const ValueKey('inspect-sheet-counter'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 12,
                height: 18,
                color: qy.ink2,
              ),
            )
          : null,
      contentPadding: EdgeInsets.zero,
      // 独立 ScaffoldMessenger，确保底板内复制提示条浮于底板之上。
      child: ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showMultiControls) _buildSwitcherStrip(context),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 为面板顶栏、边框与底部留白预留空间，避免普通单容器面板出现嵌套双滚动。
                    final maxPanelHeight = (constraints.maxHeight - 72.0).clamp(
                      200.0,
                      640.0,
                    );
                    return SingleChildScrollView(
                      key: ValueKey('inspect-sheet-scroll-${record.id}'),
                      primary: false,
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.l,
                        0,
                        AppSpacing.l,
                        AppSpacing.xl,
                      ),
                      child: _buildDetailPanel(context, record, maxPanelHeight),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
