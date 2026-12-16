import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';

/// 入口的静态内容和几何信息。浮层接手绘制期间，原行仍占据相同的布局空间。
class AppDialogOrigin {
  const AppDialogOrigin({
    required this.bounds,
    required this.corners,
    required this.headerOffset,
    required this.child,
    required this.onTransition,
  });

  final Rect bounds;
  final BorderRadius corners;
  final Offset headerOffset;
  final Widget child;
  final ValueChanged<Animation<double>> onTransition;
}

/// 从入口矩形展开一层表面。表单始终按最终宽度布局，避免动画中反复换行、
/// 重建输入控件，或为飞行动画再挂载一套相同的表单。
class AppDialogReveal extends StatelessWidget {
  const AppDialogReveal({
    required this.origin,
    required this.progress,
    required this.child,
    super.key,
  });

  final AppDialogOrigin origin;
  final Animation<double> progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final blend = progress.drive(
      CurveTween(curve: const Interval(.24, .76, curve: Curves.easeInOut)),
    );

    final headerShift = progress
        .drive(CurveTween(curve: const Interval(0, .5, curve: Curves.easeOut)))
        .drive(
          Tween(
            begin: Offset.zero,
            end: Offset(
              origin.headerOffset.dx / origin.bounds.width,
              origin.headerOffset.dy / origin.bounds.height,
            ),
          ),
        );

    return _RevealSurface(
      origin: origin,
      progress: progress,
      colors: context.qy,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          FadeTransition(
            opacity: blend,
            child: RepaintBoundary(child: child),
          ),
          // 保留原行的实际宽高，避免长模型名在交接时换行。两端的图标在淡变时对齐。
          Positioned.fromRect(
            rect: Offset.zero & origin.bounds.size,
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: ReverseAnimation(blend),
                  child: SlideTransition(
                    position: headerShift,
                    child: RepaintBoundary(child: origin.child),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RevealSurface extends SingleChildRenderObjectWidget {
  const _RevealSurface({
    required this.origin,
    required this.progress,
    required this.colors,
    required super.child,
  });

  final AppDialogOrigin origin;
  final Animation<double> progress;
  final QiaoyueColors colors;

  @override
  _RevealBox createRenderObject(BuildContext context) =>
      _RevealBox(progress, origin, colors);

  @override
  void updateRenderObject(BuildContext context, _RevealBox renderObject) =>
      renderObject.configure(origin, colors);
}

class _RevealBox extends RenderProxyBox {
  _RevealBox(this.progress, this.origin, this.colors);

  final Animation<double> progress;
  AppDialogOrigin origin;
  QiaoyueColors colors;

  void configure(AppDialogOrigin nextOrigin, QiaoyueColors nextColors) {
    if (origin == nextOrigin && colors == nextColors) return;
    origin = nextOrigin;
    colors = nextColors;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    progress.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    progress.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  Rect get paintBounds => progress.isCompleted
      ? super.paintBounds
      : super.paintBounds.expandToInclude(
          origin.bounds.shift(-localToGlobal(Offset.zero)),
        );

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      progress.isCompleted && super.hitTest(result, position: position);

  Rect get _frame {
    final end = Offset.zero & size;
    if (progress.isCompleted) return end;
    return Rect.lerp(
      origin.bounds.shift(-localToGlobal(Offset.zero)),
      end,
      progress.value,
    )!;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final delta = _frame.topLeft;
    transform.translateByDouble(delta.dx, delta.dy, 0, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final t = progress.value;
    final rect = _frame;
    final radius = BorderRadius.lerp(origin.corners, AppRadius.sheetAll, t)!;
    final clip = radius.toRRect(rect);
    // 描边、底色与内容裁剪共享同一帧的圆角矩形，反向时也没有独立的边框动画。
    final outline = clip.shift(offset);
    context.canvas
      ..drawRRect(outline, Paint()..color = colors.surface)
      ..drawDRRect(
        outline,
        outline.deflate(1),
        Paint()..color = colors.line.withValues(alpha: colors.line.a * t),
      );
    context.pushClipRRect(
      needsCompositing,
      offset,
      rect,
      clip,
      (context, offset) => super.paint(context, offset + rect.topLeft),
    );
  }
}
