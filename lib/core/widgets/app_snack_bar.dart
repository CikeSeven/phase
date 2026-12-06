import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月风格墨底提示条；保留 SDK 队列、计时与关闭语义，并补齐 420ms 回弹入场动效。
SnackBar buildAppSnackBar({required Widget content, SnackBarAction? action}) {
  return SnackBar(
    backgroundColor: Colors.transparent,
    elevation: 0,
    padding: EdgeInsets.zero,
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
    showCloseIcon: false,
    hitTestBehavior: HitTestBehavior.deferToChild,
    persist: action != null,
    content: _AnimatedSnackBarSurface(content: content, action: action),
  );
}

class _AnimatedSnackBarSurface extends StatefulWidget {
  const _AnimatedSnackBarSurface({required this.content, this.action});

  final Widget content;
  final SnackBarAction? action;

  @override
  State<_AnimatedSnackBarSurface> createState() =>
      _AnimatedSnackBarSurfaceState();
}

class _AnimatedSnackBarSurfaceState extends State<_AnimatedSnackBarSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.snackOpen,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context)) {
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = _SnackBarSurface(
      content: widget.content,
      action: widget.action,
    );
    if (AppMotion.reduce(context)) return surface;
    return AnimatedBuilder(
      animation: _controller,
      child: surface,
      builder: (context, child) {
        final raw = _controller.value;
        final opacity = Curves.easeOut.transform(
          (raw / (120 / 420)).clamp(0.0, 1.0),
        );
        final t = AppMotion.bounceCurve.transform(raw);
        final scale = 0.96 + 0.04 * t;
        final dy = 16 * (1 - t);
        return Opacity(
          opacity: opacity,
          child: Transform(
            alignment: Alignment.bottomCenter,
            transform: Matrix4.translationValues(0, dy, 0)
              ..scaleByDouble(scale, scale, 1, 1),
            child: child,
          ),
        );
      },
    );
  }
}

class _SnackBarSurface extends StatelessWidget {
  const _SnackBarSurface({required this.content, this.action});

  final Widget content;
  final SnackBarAction? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qy = context.qy;
    final action = this.action;

    return Container(
      decoration: BoxDecoration(
        color: qy.snackBg,
        borderRadius: AppRadius.controlAll,
        boxShadow: [
          BoxShadow(
            color: qy.shadow,
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(AppSpacing.l, 2, AppSpacing.xs, 2),
      child: DefaultTextStyle(
        style: theme.textTheme.bodyMedium!.copyWith(
          color: qy.snackFg,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            var stackAction = false;
            if (action != null) {
              final painter = TextPainter(
                text: TextSpan(
                  text: action.label,
                  style: theme.textTheme.labelLarge,
                ),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout();
              final actionWidth = painter.width + AppSpacing.l * 2;
              painter.dispose();
              stackAction = actionWidth > constraints.maxWidth * 0.25;
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: content,
                      ),
                    ),
                    if (action != null && !stackAction)
                      TextButtonTheme(
                        data: TextButtonThemeData(
                          style: TextButton.styleFrom(
                            foregroundColor: qy.snackFg,
                          ),
                        ),
                        child: action,
                      ),
                    IconButton(
                      tooltip: '关闭提示',
                      iconSize: 18,
                      color: qy.snackFg,
                      onPressed: () => ScaffoldMessenger.of(context)
                          .hideCurrentSnackBar(
                            reason: SnackBarClosedReason.dismiss,
                          ),
                      icon: const Icon(LucideIcons.x),
                    ),
                  ],
                ),
                if (action != null && stackAction)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButtonTheme(
                      data: TextButtonThemeData(
                        style: TextButton.styleFrom(
                          foregroundColor: qy.snackFg,
                        ),
                      ),
                      child: action,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
