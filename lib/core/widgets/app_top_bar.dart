import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_spacing.dart';
import '../theme/app_theme.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月顶栏：64dp 高、与画布同色、默认无底部分割线。
class AppTopBar extends StatelessWidget implements PreferredSizeWidget {
  const AppTopBar({
    required this.title,
    super.key,
    this.leading,
    this.actions = const [],
    this.automaticallyImplyLeading = true,
    this.toolbarHeight = 64,
    this.showDivider = false,
    this.titleSpacing = AppSpacing.s,
    this.bottom,
  });

  final Widget title;
  final Widget? leading;
  final List<Widget> actions;
  final bool automaticallyImplyLeading;
  final double toolbarHeight;
  final bool showDivider;
  final double titleSpacing;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize =>
      Size.fromHeight(toolbarHeight + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppBar(
      title: title,
      leading: leading ?? _impliedLeading(context),
      automaticallyImplyLeading: automaticallyImplyLeading,
      actions: actions,
      actionsPadding: const EdgeInsets.only(right: AppSpacing.s),
      toolbarHeight: toolbarHeight,
      bottom: bottom,
      titleSpacing: titleSpacing,
      centerTitle: false,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      // backgroundColor 为全透明（RGB=0），不显式传入时 AppBar 会误判为深色底，
      // 导致浅色模式下状态栏字标变成白色。
      systemOverlayStyle:
          AppBarTheme.of(context).systemOverlayStyle ??
          AppTheme.systemOverlayStyleFor(Theme.of(context).brightness),
      elevation: 0,
      scrolledUnderElevation: 0,
      shape: const RoundedRectangleBorder(),
      flexibleSpace: Padding(
        padding: EdgeInsets.only(bottom: bottom?.preferredSize.height ?? 0),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: qy.bg,
            border: showDivider
                ? Border(bottom: BorderSide(color: qy.line))
                : null,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  Widget? _impliedLeading(BuildContext context) {
    if (!automaticallyImplyLeading) return null;
    final scaffold = Scaffold.maybeOf(context);
    final localizations = MaterialLocalizations.of(context);
    if (scaffold?.hasDrawer == true) {
      return IconButton(
        tooltip: localizations.openAppDrawerTooltip,
        onPressed: scaffold!.openDrawer,
        icon: QiaoyueDrawerMenuIcon(color: context.qy.ink),
      );
    }
    final route = ModalRoute.of(context);
    if (route?.impliesAppBarDismissal != true) return null;
    final close = route is PageRoute && route.fullscreenDialog;
    return IconButton(
      tooltip: close
          ? localizations.closeButtonTooltip
          : localizations.backButtonTooltip,
      onPressed: () => Navigator.of(context).maybePop(),
      icon: Icon(
        close ? LucideIcons.x : LucideIcons.arrowLeft,
        size: 22,
        color: context.qy.ink,
      ),
    );
  }
}

/// 巧月顶栏非对称三横菜单图标（M4 7h16 / M4 12h10 / M4 17h16）。
class QiaoyueDrawerMenuIcon extends StatelessWidget {
  const QiaoyueDrawerMenuIcon({super.key, this.size = 22, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _DrawerMenuIconPainter(color ?? context.qy.ink),
    );
  }
}

class _DrawerMenuIconPainter extends CustomPainter {
  const _DrawerMenuIconPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24;
    final sy = size.height / 24;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2 * sx
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(4 * sx, 7 * sy), Offset(20 * sx, 7 * sy), paint);
    canvas.drawLine(Offset(4 * sx, 12 * sy), Offset(14 * sx, 12 * sy), paint);
    canvas.drawLine(Offset(4 * sx, 17 * sy), Offset(20 * sx, 17 * sy), paint);
  }

  @override
  bool shouldRepaint(_DrawerMenuIconPainter old) => old.color != color;
}
