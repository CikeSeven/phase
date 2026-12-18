import 'package:flutter/material.dart';

import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/utils/external_web_link.dart';
import '../../../../core/widgets/app_sheet.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Collapsible provenance / references footer for GFM footnotes and web search citations.
class FootnoteBlockRenderer implements BlockRenderer {
  const FootnoteBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as FootnoteListPayload;
    if (payload.entries.isEmpty) return const SizedBox.shrink();
    return _FootnoteSection(entries: payload.entries, ctx: ctx);
  }
}

/// Shows a lightweight Qiaoyue bottom sheet inspecting a tapped inline citation.
Future<void> showCitationProvenanceSheet(
  BuildContext context, {
  required String refId,
  FootnoteEntryIR? entry,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: AppMotion.sheetStyle(context),
    builder: (sheetCtx) {
      final qy = sheetCtx.qy;
      final url = entry?.url;
      return AppSheet(
        title: '引用溯源 · [$refId]',
        scrollableChild: false,
        fitContent: true,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                entry != null && entry.text.isNotEmpty
                    ? entry.text
                    : '未在当前回复末尾找到编号为 [$refId] 的参考来源说明。',
                style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink3),
              ),
              if (url != null && url.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.m),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      openExternalWebLink(context, url);
                    },
                    icon: const QiaoyueIcon(
                      QiaoyueIcons.externalOpen,
                      size: 15,
                    ),
                    label: const Text('打开来源链接'),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class _FootnoteSection extends StatefulWidget {
  const _FootnoteSection({required this.entries, required this.ctx});

  final List<FootnoteEntryIR> entries;
  final BlockRenderContext ctx;

  @override
  State<_FootnoteSection> createState() => _FootnoteSectionState();
}

class _FootnoteSectionState extends State<_FootnoteSection>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      value: 0.0,
      duration: AppMotion.expansionOpen,
      reverseDuration: AppMotion.expansionClose,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    final next = !_expanded;
    setState(() => _expanded = next);
    if (AppMotion.reduce(context)) {
      _controller.value = next ? 1.0 : 0.0;
      return;
    }
    _controller.animateTo(
      next ? 1.0 : 0.0,
      duration: next ? AppMotion.expansionOpen : AppMotion.expansionClose,
      curve: AppMotion.criticalCurve,
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Material(
        color: qy.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.innerAll,
          side: BorderSide(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectionContainer.disabled(
              child: InkWell(
                onTap: _toggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      QiaoyueIcon(
                        QiaoyueIcons.footnote,
                        size: 15,
                        color: qy.ink2,
                      ),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(
                        child: Text(
                          '参考来源 · ${widget.entries.length} 条',
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                      AnimatedBuilder(
                        animation: _controller,
                        builder: (context, child) => Transform.rotate(
                          angle: _controller.value * 3.141592653589793,
                          child: child,
                        ),
                        child: QiaoyueIcon(
                          QiaoyueIcons.chevronDown,
                          size: 16,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                if (_controller.value <= 0.001) return const SizedBox.shrink();
                return ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: _controller.value.clamp(0.0, 1.0),
                    child: Opacity(
                      opacity: _controller.value.clamp(0.0, 1.0),
                      child: child,
                    ),
                  ),
                );
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const QiaoyueDashedDivider(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.entries.length; i++) ...[
                          if (i > 0) ...[
                            const SizedBox(height: 6),
                            const QiaoyueDashedDivider(),
                            const SizedBox(height: 6),
                          ],
                          _FootnoteRow(
                            entry: widget.entries[i],
                            qy: qy,
                            ctx: widget.ctx,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FootnoteRow extends StatelessWidget {
  const _FootnoteRow({
    required this.entry,
    required this.qy,
    required this.ctx,
  });

  final FootnoteEntryIR entry;
  final QiaoyueColors qy;
  final BlockRenderContext ctx;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionContainer.disabled(
          child: Container(
            margin: const EdgeInsets.only(top: 2),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: qy.tag,
              borderRadius: AppRadius.tagAll,
            ),
            child: Text(
              entry.label,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 15,
                fontWeight: FontWeight.w600,
                color: qy.ink3,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: entry.children.isNotEmpty
              ? ctx.renderNestedBlocks(entry.children)
              : Text(
                  entry.text,
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink3,
                  ),
                ),
        ),
      ],
    );
  }
}
