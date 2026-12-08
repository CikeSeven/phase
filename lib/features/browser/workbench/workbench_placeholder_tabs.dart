import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';

/// 文件管理占位页（严格对齐设计稿 05）。
class WorkbenchFilesPlaceholderView extends StatelessWidget {
  const WorkbenchFilesPlaceholderView({
    required this.onCollapse,
    required this.onCloseTab,
    this.workspacePath = '~/workspace',
    this.onHeaderDragStart,
    this.onHeaderDragUpdate,
    this.onHeaderDragEnd,
    this.onHeaderDragCancel,
    super.key,
  });

  final VoidCallback onCollapse;
  final VoidCallback onCloseTab;
  final String workspacePath;
  final GestureDragStartCallback? onHeaderDragStart;
  final GestureDragUpdateCallback? onHeaderDragUpdate;
  final GestureDragEndCallback? onHeaderDragEnd;
  final GestureDragCancelCallback? onHeaderDragCancel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: onHeaderDragStart,
          onHorizontalDragUpdate: onHeaderDragUpdate,
          onHorizontalDragEnd: onHeaderDragEnd,
          onHorizontalDragCancel: onHeaderDragCancel,
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  _WorkbenchCollapseIconButton(onPressed: onCollapse),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '文件',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.serif(
                            fontSize: 18,
                            height: 24,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        Text(
                          workspacePath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 16,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(40, 96, 40, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SilkThreadIllustration(
                    threadColor: qy.thread,
                    accentColor: qy.accent,
                    bgColor: qy.bg,
                    hollowNode: false,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    '文件管理',
                    style: QiaoyueTypography.serif(
                      fontSize: 22,
                      height: 30,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '在这里浏览和预览工作区文件，功能正在开发。',
                    style: TextStyle(
                      fontSize: 15,
                      height: 24 / 15,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton(
                      key: const ValueKey('workbench-files-close-tab'),
                      onPressed: onCloseTab,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        foregroundColor: qy.ink,
                        side: BorderSide(color: qy.outline),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('关闭标签'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 侧问占位页（严格对齐设计稿 06）。
class WorkbenchSideAskPlaceholderView extends StatelessWidget {
  const WorkbenchSideAskPlaceholderView({
    required this.onCollapse,
    this.conversationTitle,
    this.onHeaderDragStart,
    this.onHeaderDragUpdate,
    this.onHeaderDragEnd,
    this.onHeaderDragCancel,
    super.key,
  });

  final VoidCallback onCollapse;
  final String? conversationTitle;
  final GestureDragStartCallback? onHeaderDragStart;
  final GestureDragUpdateCallback? onHeaderDragUpdate;
  final GestureDragEndCallback? onHeaderDragEnd;
  final GestureDragCancelCallback? onHeaderDragCancel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final cleanTitle = conversationTitle?.trim() ?? '';
    final subtitle = cleanTitle.isEmpty ? '基于当前对话' : '基于当前对话 · $cleanTitle';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: onHeaderDragStart,
          onHorizontalDragUpdate: onHeaderDragUpdate,
          onHorizontalDragEnd: onHeaderDragEnd,
          onHorizontalDragCancel: onHeaderDragCancel,
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  _WorkbenchCollapseIconButton(onPressed: onCollapse),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '侧问',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.serif(
                            fontSize: 18,
                            height: 24,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 16 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(40, 96, 40, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SilkThreadIllustration(
                    threadColor: qy.thread,
                    accentColor: qy.accent,
                    bgColor: qy.bg,
                    hollowNode: true,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    '侧问',
                    style: QiaoyueTypography.serif(
                      fontSize: 22,
                      height: 30,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '另起一问，不打断主对话，回答不写入主线。功能正在开发。',
                    style: TextStyle(
                      fontSize: 15,
                      height: 24 / 15,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // 输入栏占位：禁用态（严格对齐设计稿 06）。
        Container(
          key: const ValueKey('workbench-sideask-disabled-composer'),
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
          decoration: BoxDecoration(
            color: qy.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: qy.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '侧问开发中',
                style: TextStyle(
                  fontSize: 16,
                  height: 24 / 16,
                  color: qy.disFg,
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: Semantics(
                  button: true,
                  enabled: false,
                  label: '发送',
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: qy.disBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(LucideIcons.arrowUp, size: 20, color: qy.disFg),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WorkbenchCollapseIconButton extends StatelessWidget {
  const _WorkbenchCollapseIconButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      label: '收起工作台',
      child: Tooltip(
        message: '收起工作台',
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 40,
            height: 44,
            child: Center(
              child: Icon(LucideIcons.panelRightClose, size: 20, color: qy.ink),
            ),
          ),
        ),
      ),
    );
  }
}

/// 170×110 巧月丝线插画（严格复刻设计稿 05 / 06 SVG 贝塞尔路径与节点坐标）。
class _SilkThreadIllustration extends StatelessWidget {
  const _SilkThreadIllustration({
    required this.threadColor,
    required this.accentColor,
    required this.bgColor,
    required this.hollowNode,
  });

  final Color threadColor;
  final Color accentColor;
  final Color bgColor;
  final bool hollowNode;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        width: 170,
        height: 110,
        child: CustomPaint(
          painter: _SilkThreadPainter(
            threadColor: threadColor,
            accentColor: accentColor,
            bgColor: bgColor,
            hollowNode: hollowNode,
          ),
        ),
      ),
    );
  }
}

class _SilkThreadPainter extends CustomPainter {
  const _SilkThreadPainter({
    required this.threadColor,
    required this.accentColor,
    required this.bgColor,
    required this.hollowNode,
  });

  final Color threadColor;
  final Color accentColor;
  final Color bgColor;
  final bool hollowNode;

  @override
  void paint(Canvas canvas, Size size) {
    // M4 98 C 40 98, 52 24, 96 36 S 146 84, 160 18
    // 平滑二段三次贝塞尔：控制点 1 = 2*(96,36) - (52,24) = (140, 48)。
    final path = Path()
      ..moveTo(4, 98)
      ..cubicTo(40, 98, 52, 24, 96, 36)
      ..cubicTo(140, 48, 146, 84, 160, 18);
    canvas.drawPath(
      path,
      Paint()
        ..color = threadColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );

    if (hollowNode) {
      canvas.drawCircle(const Offset(70, 62), 4, Paint()..color = bgColor);
      canvas.drawCircle(
        const Offset(70, 62),
        4,
        Paint()
          ..color = threadColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    } else {
      canvas.save();
      canvas.translate(70, 62);
      canvas.rotate(0.7853981633974483); // 45°
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(-4, -4, 8, 8),
          const Radius.circular(2),
        ),
        Paint()..color = threadColor,
      );
      canvas.restore();
    }

    canvas.drawCircle(const Offset(160, 18), 5, Paint()..color = accentColor);
  }

  @override
  bool shouldRepaint(_SilkThreadPainter oldDelegate) =>
      threadColor != oldDelegate.threadColor ||
      accentColor != oldDelegate.accentColor ||
      bgColor != oldDelegate.bgColor ||
      hollowNode != oldDelegate.hollowNode;
}
