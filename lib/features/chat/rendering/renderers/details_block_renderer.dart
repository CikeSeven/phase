import 'package:flutter/material.dart';

import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Qiaoyue collapsible `<details>` / `:::details` container with recursive child blocks
/// and motion strictly adhering to `docs/rules/motion.md` (immediate-start smooth-stop).
class DetailsBlockRenderer implements BlockRenderer {
  const DetailsBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as DetailsBlockPayload;
    return _DetailsCard(payload: payload, ctx: ctx);
  }
}

class _DetailsCard extends StatefulWidget {
  const _DetailsCard({required this.payload, required this.ctx});

  final DetailsBlockPayload payload;
  final BlockRenderContext ctx;

  @override
  State<_DetailsCard> createState() => _DetailsCardState();
}

class _DetailsCardState extends State<_DetailsCard>
    with SingleTickerProviderStateMixin {
  late bool _expanded;
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _expanded = widget.payload.defaultOpen;
    _controller = AnimationController(
      vsync: this,
      value: _expanded ? 1.0 : 0.0,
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
    // Per docs/rules/motion.md §1: drive controller directly with forward criticalCurve
    // so both open AND close move immediately on frame 1 and decelerate at the end.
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
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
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
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      AnimatedBuilder(
                        animation: _controller,
                        builder: (context, child) => Transform.rotate(
                          angle: _controller.value * 1.5707963267948966,
                          child: child,
                        ),
                        child: QiaoyueIcon(
                          QiaoyueIcons.chevronRight,
                          size: 16,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(
                        child: Text(
                          widget.payload.summary,
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ),
                      if (!widget.payload.closed)
                        Text(
                          '生成中…',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: qy.accent,
                            fontWeight: FontWeight.w500,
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
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                    child: widget.ctx.renderNestedBlocks(
                      widget.payload.children,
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
