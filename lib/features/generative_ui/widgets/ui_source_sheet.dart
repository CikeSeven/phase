import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat/chat_code_highlighter.dart';
import '../engine/ui_branch_topology.dart';
import '../models/ui_document.dart';

/// 打开生成式 UI 的只读「查看描述」底板（含语法高亮源码、校验诊断与版本链）。
Future<void> showUiSourceSheet(
  BuildContext context, {
  required UiDocument doc,
  List<UiDiagnostic>? diagnostics,
  List<UiVersionEntry> versions = const [],
  String? initialTab,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: AppMotion.sheetStyle(context),
    builder: (context) => _UiSourceSheetBody(
      doc: doc,
      diagnostics: diagnostics ?? doc.diagnostics,
      versions: versions,
      initialTab: initialTab,
    ),
  );
}

enum _SourceTab { source, diagnostics, versions }

class _UiSourceSheetBody extends StatefulWidget {
  const _UiSourceSheetBody({
    required this.doc,
    required this.diagnostics,
    required this.versions,
    this.initialTab,
  });

  final UiDocument doc;
  final List<UiDiagnostic> diagnostics;
  final List<UiVersionEntry> versions;
  final String? initialTab;

  @override
  State<_UiSourceSheetBody> createState() => _UiSourceSheetBodyState();
}

class _UiSourceSheetBodyState extends State<_UiSourceSheetBody> {
  late _SourceTab _tab;
  String? _selectedSourceOverride;

  @override
  void initState() {
    super.initState();
    if (widget.initialTab == 'versions' && widget.versions.length > 1) {
      _tab = _SourceTab.versions;
    } else if (widget.initialTab == 'diagnostics' &&
        widget.diagnostics.isNotEmpty) {
      _tab = _SourceTab.diagnostics;
    } else {
      _tab = _SourceTab.source;
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final title = widget.doc.title?.trim().isNotEmpty == true
        ? widget.doc.title!.trim()
        : widget.doc.id;
    final activeSource = _selectedSourceOverride ?? widget.doc.rawSource;
    final options = <({_SourceTab value, String label})>[
      (value: _SourceTab.source, label: '描述源码'),
      if (widget.diagnostics.isNotEmpty)
        (
          value: _SourceTab.diagnostics,
          label: '诊断 (${widget.diagnostics.length})',
        ),
      if (widget.versions.length > 1)
        (value: _SourceTab.versions, label: '版本 (${widget.versions.length})'),
    ];

    return AppSheet(
      title: title,
      subtitle: 'v${widget.doc.revision} · ${widget.doc.nodeCount} 节点',
      scrollableChild: true,
      titleTrailing: IconButton(
        tooltip: '复制描述',
        icon: QiaoyueIcon(QiaoyueIcons.copy, size: 18, color: qy.ink2),
        onPressed: () {
          Clipboard.setData(ClipboardData(text: activeSource));
          ScaffoldMessenger.of(context)
              .showSnackBar(buildAppSnackBar(content: const Text('已复制界面描述')));
        },
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (options.length > 1) ...[
            QiaoyueSegmentedControl<_SourceTab>(
              value: _tab,
              height: 38,
              options: options,
              onChanged: (next) => setState(() => _tab = next),
            ),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: switch (_tab) {
              _SourceTab.source => _buildSourceView(context, activeSource),
              _SourceTab.diagnostics => _buildDiagnosticsView(context),
              _SourceTab.versions => _buildVersionsView(context),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSourceView(BuildContext context, String source) {
    final qy = context.qy;
    final style = QiaoyueTypography.mono(
      fontSize: 12,
      height: 19,
      color: qy.ink,
    );
    final parsed = ChatCodeHighlighter.parse(source, 'xml');
    final span = ChatCodeHighlighter.render(context, parsed, source, style);

    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectionArea(
            child: HighlightedCodeText(
              source,
              highlightSpan: span,
              style: style,
              softWrap: false,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDiagnosticsView(BuildContext context) {
    final qy = context.qy;
    final items = widget.diagnostics;
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final d = items[index];
        final isErr = d.severity == UiDiagnosticSeverity.error;
        final isWarn = d.severity == UiDiagnosticSeverity.warning;
        final bg = isErr || isWarn ? qy.errBg : qy.code;
        final border = isErr || isWarn ? qy.errBorder : qy.line;
        final fg = isErr || isWarn ? qy.err : qy.ink2;
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              QiaoyueIcon(
                isErr
                    ? QiaoyueIcons.error
                    : (isWarn ? QiaoyueIcons.warning : QiaoyueIcons.note),
                size: 16,
                color: fg,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      d.message,
                      style: TextStyle(
                        fontSize: 13,
                        height: 19 / 13,
                        color: qy.ink,
                      ),
                    ),
                    if (d.nodeKey != null || d.code != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (d.code != null) d.code!,
                          if (d.nodeKey != null) d.nodeKey!,
                        ].join(' · '),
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
            ],
          ),
        );
      },
    );
  }

  Widget _buildVersionsView(BuildContext context) {
    final qy = context.qy;
    return ListView.separated(
      itemCount: widget.versions.length,
      separatorBuilder: (_, _) => const QiaoyueDashedDivider(),
      itemBuilder: (context, index) {
        final v = widget.versions[index];
        return InkWell(
          onTap: () => setState(() {
            _selectedSourceOverride = v.rawSource;
            _tab = _SourceTab.source;
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            child: Row(
              children: [
                Text(
                  'v${v.revision}',
                  style: QiaoyueTypography.mono(
                    fontSize: 13,
                    height: 18,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(width: 8),
                if (v.isCurrent)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: qy.readyBg,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      '当前版本',
                      style: TextStyle(
                        fontSize: 11,
                        height: 14 / 11,
                        fontWeight: FontWeight.w600,
                        color: qy.ready,
                      ),
                    ),
                  )
                else
                  Text(
                    '历史快照',
                    style: TextStyle(
                      fontSize: 12,
                      height: 18 / 12,
                      color: qy.ink2,
                    ),
                  ),
                const Spacer(),
                Text(
                  '查看源码',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(width: 4),
                QiaoyueIcon(
                  QiaoyueIcons.chevronRight,
                  size: 14,
                  color: qy.ink2,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
