import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_dialog.dart';
import 'qiaoyue_motion.dart';
import 'icons/icons.dart';

/// 巧月水平虚线分隔符（`dashed` 颜色，dash=3, gap=3）。
class QiaoyueDashedDivider extends StatelessWidget {
  const QiaoyueDashedDivider({
    super.key,
    this.indent = 0,
    this.endIndent = 0,
    this.color,
    this.thickness = 1,
  });

  final double indent;
  final double endIndent;
  final Color? color;
  final double thickness;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.qy.dashed;
    return Padding(
      padding: EdgeInsetsDirectional.only(start: indent, end: endIndent),
      child: SizedBox(
        height: thickness,
        width: double.infinity,
        child: CustomPaint(
          painter: _DashedLinePainter(color: c, strokeWidth: thickness),
        ),
      ),
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter({required this.color, required this.strokeWidth});

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth;
    final y = size.height / 2;
    var x = 0.0;
    const dash = 3.0;
    const gap = 3.0;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + dash, size.width), y),
        paint,
      );
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_DashedLinePainter old) =>
      old.color != color || old.strokeWidth != strokeWidth;
}

/// 巧月设置分组卡片：`surface` 底色 + `1dp line` 描边 + 圆角 `14`，自动在子项间插入虚线。
/// 巧月分区标签（高 20dp、左右 4dp 内距、13/18 w600 `ink2`）。
class QiaoyueSectionHeader extends StatelessWidget {
  const QiaoyueSectionHeader({
    required this.title,
    super.key,
    this.trailing,
    this.danger = false,
  });

  final String title;
  final Widget? trailing;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 13,
                height: 20 / 13,
                fontWeight: FontWeight.w600,
                color: danger ? qy.err : qy.ink2,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class QiaoyueGroupedCard extends StatelessWidget {
  const QiaoyueGroupedCard({
    required this.children,
    super.key,
    this.dividerIndent = 0,
    this.dividerEndIndent = 0,
    this.borderRadius = AppRadius.panelAll,
    this.backgroundColor,
    this.borderColor,
  });

  final List<Widget> children;
  final double dividerIndent;
  final double dividerEndIndent;
  final BorderRadius borderRadius;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Material(
      color: backgroundColor ?? qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: BorderSide(color: borderColor ?? qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              QiaoyueDashedDivider(
                indent: dividerIndent,
                endIndent: dividerEndIndent,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 巧月标准设置行（最小高 56dp）：36×36 圆角 10 图标框 + 15/22 w500 标题 + 实时值副标题 + 尾随控件。
class QiaoyueSettingsRow extends StatelessWidget {
  const QiaoyueSettingsRow({
    required this.title,
    super.key,
    this.subtitle,
    this.subtitleColor,
    this.icon,
    this.iconMotion,
    this.iconTrigger,
    this.leading,
    this.trailing,
    this.trailingValue,
    this.trailingText,
    this.showChevron,
    this.danger = false,
    this.onTap,
    this.onLongPress,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
  });

  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final QiaoyueIconData? icon;

  /// 行图标的触发动效：[iconTrigger] 变为新的非空值时播放一次（如开启通知时摇铃）。
  final QiaoyueMotion? iconMotion;
  final Object? iconTrigger;
  final Widget? leading;
  final Widget? trailing;
  final String? trailingValue;
  final String? trailingText;
  final bool? showChevron;
  final bool danger;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final resolvedTrailingText = trailingText ?? trailingValue;
    final resolvedShowChevron = showChevron ?? (onTap != null);
    final leadingWidget =
        leading ??
        (icon != null
            ? ExcludeSemantics(
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: danger ? qy.errBg : qy.user,
                    borderRadius: AppRadius.innerAll,
                  ),
                  alignment: Alignment.center,
                  child: iconMotion == null
                      ? QiaoyueIcon(
                          icon,
                          size: 18,
                          color: danger ? qy.err : qy.ink,
                        )
                      : QiaoyueAnimatedIcon.trigger(
                          iconMotion!,
                          trigger: iconTrigger,
                          icon: icon,
                          size: 18,
                          color: danger ? qy.err : qy.ink,
                        ),
                ),
              )
            : null);

    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            if (leadingWidget != null) ...[
              leadingWidget,
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      height: 22 / 15,
                      fontWeight: FontWeight.w500,
                      color: danger ? qy.err : qy.ink,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: subtitleColor ?? qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (resolvedTrailingText != null) ...[
              const SizedBox(width: 8),
              Text(
                resolvedTrailingText,
                style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.ink2),
              ),
            ],
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            if (resolvedShowChevron) ...[
              const SizedBox(width: 4),
              ExcludeSemantics(
                child: QiaoyueIcon(
                  QiaoyueIcons.chevronRight,
                  size: 18,
                  color: qy.ink2,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (onTap == null && onLongPress == null) return content;
    return InkWell(onTap: onTap, onLongPress: onLongPress, child: content);
  }
}

/// 巧月状态徽章语义档位。
enum QiaoyuePillTone { ready, warning, progress, neutral }

/// 巧月状态徽章（高 22dp、圆角 11、6dp 圆点 + 12 w600 文字）。
class QiaoyueStatusPill extends StatelessWidget {
  const QiaoyueStatusPill({
    required this.label,
    required this.tone,
    super.key,
    this.showDot = true,
  });

  final String label;
  final QiaoyuePillTone tone;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final (bg, fg) = switch (tone) {
      QiaoyuePillTone.ready => (qy.readyBg, qy.ready),
      QiaoyuePillTone.warning => (qy.errBg, qy.err),
      QiaoyuePillTone.progress => (qy.halo, qy.accent),
      QiaoyuePillTone.neutral => (qy.track, qy.ink2),
    };
    return Container(
      constraints: const BoxConstraints(minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            ExcludeSemantics(
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
              ),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
              color: fg,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ],
      ),
    );
  }
}

/// 巧月分段选择器（高 44dp、`track` 底、圆角 12、`surface` 滑块圆角 9 + 滑块弹簧）。
class QiaoyueSegmentedControl<T> extends StatelessWidget {
  const QiaoyueSegmentedControl({
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
    this.height = 44,
  });

  final T value;
  final List<({T value, String label})> options;
  final ValueChanged<T>? onChanged;
  final double height;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final selectedIndex = math.max(
      0,
      options.indexWhere((o) => o.value == value),
    );

    final disabled = onChanged == null;
    final colorDuration = reduced ? Duration.zero : AppMotion.colorTransition;

    return Container(
      height: height,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: qy.track,
        borderRadius: AppRadius.controlAll,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final count = math.max(1, options.length);
          final itemW = constraints.maxWidth / count;
          final rtl = Directionality.of(context) == TextDirection.rtl;
          return Stack(
            children: [
              // 每格宽度只在布局变化时计算。选中态按格宽平移，不让整排文字逐帧布局。
              PositionedDirectional(
                start: 0,
                top: 0,
                bottom: 0,
                width: itemW,
                child: AnimatedSlide(
                  duration: reduced ? Duration.zero : AppMotion.snapDuration,
                  curve: AppMotion.snapCurve,
                  offset: Offset(
                    (rtl ? -selectedIndex : selectedIndex).toDouble(),
                    0,
                  ),
                  child: AnimatedOpacity(
                    duration: colorDuration,
                    curve: Curves.easeOut,
                    opacity: disabled ? 0 : 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: qy.surface,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: [
                          BoxShadow(
                            color: qy.shadow,
                            blurRadius: 3,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (final option in options)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: !disabled && option.value == value,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: disabled
                              ? null
                              : () => onChanged!(option.value),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: AnimatedDefaultTextStyle(
                                duration: colorDuration,
                                curve: Curves.easeOut,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 18 / 13,
                                  fontWeight: !disabled && option.value == value
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: disabled
                                      ? qy.disFg
                                      : (option.value == value
                                            ? qy.ink
                                            : qy.ink2),
                                ),
                                child: Text(
                                  option.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 巧月 `track` 底搜索栏（高 44dp、圆角 12）；传入 `onTap` 时表现为按钮入口。
///
/// 不用 `code` 底：它与画布 `bg` 几乎同色，放在页面上辨认不出输入区域；
/// `track` 在画布与 `surface`（侧栏、底板）上都能区分出来。
class QiaoyueSearchBar extends StatelessWidget {
  const QiaoyueSearchBar({
    required this.hintText,
    super.key,
    this.controller,
    this.focusNode,
    this.onChanged,
    this.onClear,
    this.onTap,
    this.autofocus = false,
  });

  final String hintText;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final VoidCallback? onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (onTap != null && controller == null) {
      return Semantics(
        button: true,
        label: hintText,
        child: Material(
          color: qy.track,
          borderRadius: AppRadius.controlAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    QiaoyueIcon(QiaoyueIcons.search, size: 16, color: qy.ink2),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        hintText,
                        style: TextStyle(fontSize: 14, color: qy.ink2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final text = controller?.text ?? '';
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: qy.track,
        borderRadius: AppRadius.controlAll,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.center,
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.search, size: 16, color: qy.ink2),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              onChanged: onChanged,
              style: TextStyle(fontSize: 14, color: qy.ink),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: hintText,
                hintStyle: TextStyle(fontSize: 14, color: qy.ink2),
              ),
            ),
          ),
          if (text.isNotEmpty)
            Tooltip(
              message: '清除搜索',
              child: Semantics(
                button: true,
                label: '清除搜索',
                child: GestureDetector(
                  onTap: () {
                    controller?.clear();
                    onChanged?.call('');
                    onClear?.call();
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: QiaoyueIcon(
                      QiaoyueIcons.close,
                      size: 16,
                      color: qy.ink2,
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

/// 表单字段上方标签（13/18 w600 `ink2`，必填后附茜色 `*`）。
class QiaoyueFieldLabel extends StatelessWidget {
  const QiaoyueFieldLabel(this.text, {super.key, this.requiredField = false});

  final String text;
  final bool requiredField;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text.rich(
        TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: FontWeight.w600,
            color: qy.ink2,
          ),
          children: [
            if (requiredField)
              TextSpan(
                text: ' *',
                style: TextStyle(color: qy.accent, fontWeight: FontWeight.w600),
              ),
          ],
        ),
      ),
    );
  }
}

/// 表单字段校验错误行（12/18 赭色图标 + 纠正说明）。
class QiaoyueFieldError extends StatelessWidget {
  const QiaoyueFieldError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: QiaoyueIcon(QiaoyueIcons.error, size: 14, color: qy.err),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.err),
            ),
          ),
        ],
      ),
    );
  }
}

/// 巧月底部浮动保存条（仅在表单有未保存更改时显示）。
class QiaoyueSaveBar extends StatelessWidget {
  const QiaoyueSaveBar({
    required this.dirtyCount,
    required this.onSave,
    super.key,
    this.errorCount = 0,
    this.saving = false,
    this.onDiscard,
    this.saveLabel = '保存',
  });

  final int dirtyCount;
  final int errorCount;
  final bool saving;
  final VoidCallback? onDiscard;
  final VoidCallback? onSave;
  final String saveLabel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final statusText = errorCount > 0
        ? '有 $errorCount 处需要修正'
        : '$dirtyCount 处更改未保存';
    final canSave = !saving && errorCount == 0 && onSave != null;

    return QiaoyueReveal(
      kind: QiaoyueRevealKind.card,
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
            decoration: BoxDecoration(
              color: qy.inkBtn,
              borderRadius: AppRadius.panelAll,
              boxShadow: [
                BoxShadow(
                  color: qy.shadow,
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final statusRow = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (errorCount > 0) ...[
                      QiaoyueIcon(QiaoyueIcons.error, size: 16, color: qy.err),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          fontWeight: FontWeight.w500,
                          color: qy.onInkBtn,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ),
                  ],
                );
                final discardButton = onDiscard == null
                    ? null
                    : TextButton(
                        onPressed: saving ? null : onDiscard,
                        style: TextButton.styleFrom(
                          foregroundColor: qy.onInkBtn.withValues(alpha: 0.8),
                          minimumSize: const Size(44, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.innerAll,
                          ),
                        ),
                        child: const Text(
                          '放弃',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                final saveButton = Material(
                  color: canSave
                      ? qy.surface
                      : qy.onInkBtn.withValues(alpha: 0.16),
                  borderRadius: AppRadius.innerAll,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: canSave ? onSave : null,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            saving ? '保存中…' : saveLabel,
                            style: TextStyle(
                              fontSize: 14,
                              height: 20 / 14,
                              fontWeight: FontWeight.w600,
                              color: canSave
                                  ? qy.ink
                                  : qy.onInkBtn.withValues(alpha: 0.45),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                final stackActions =
                    constraints.maxWidth < 300 ||
                    MediaQuery.textScalerOf(context).scale(14) >= 20;
                if (stackActions) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      statusRow,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 6,
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [?discardButton, saveButton],
                        ),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: statusRow),
                    if (discardButton != null) ...[
                      discardButton,
                      const SizedBox(width: 4),
                    ],
                    saveButton,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 巧月状态横幅（赭色错误/提醒、苔色就绪、茜色进行中）。
class QiaoyueStatusBanner extends StatelessWidget {
  const QiaoyueStatusBanner({
    required this.icon,
    required this.title,
    super.key,
    this.message,
    this.tone = QiaoyuePillTone.warning,
    this.action,
    this.motion,
  });

  final QiaoyueIconData icon;
  final String title;
  final String? message;
  final QiaoyuePillTone tone;
  final Widget? action;

  /// 横幅出现（或图标换成另一枚）时播放一次的动效，如连接成功的描线打勾。
  final QiaoyueMotion? motion;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final (bg, border, fg) = switch (tone) {
      QiaoyuePillTone.warning => (qy.errBg, qy.errBorder, qy.err),
      QiaoyuePillTone.ready => (qy.readyBg, qy.line, qy.ready),
      QiaoyuePillTone.progress => (qy.halo, qy.line, qy.accent),
      QiaoyuePillTone.neutral => (qy.code, qy.line, qy.ink2),
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: motion == null
                    ? QiaoyueIcon(icon, size: 18, color: fg)
                    : QiaoyueAnimatedIcon.trigger(
                        motion!,
                        trigger: icon,
                        icon: icon,
                        playOnMount: true,
                        size: 18,
                        color: fg,
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                    if (message != null && message!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        message!,
                        style: TextStyle(
                          fontSize: 13,
                          height: 19 / 13,
                          color: qy.ink3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    );
  }
}

/// 巧月空状态丝线曲线 + 茜色结插画（严格还原 Prototype SVG 路径与分阶段动效：
/// 左茜线 620ms 缓出描边 → 410ms 起茜结 420ms 回弹弹出 → 490ms 起右丝线 500ms 缓出描边）。
class QiaoyueThreadEmptyArtwork extends StatefulWidget {
  const QiaoyueThreadEmptyArtwork({
    super.key,
    this.width = 150,
    this.height = 96,
  });

  final double width;
  final double height;

  @override
  State<QiaoyueThreadEmptyArtwork> createState() =>
      _QiaoyueThreadEmptyArtworkState();
}

class _QiaoyueThreadEmptyArtworkState extends State<QiaoyueThreadEmptyArtwork>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: AppMotion.emptyTotalDraw,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context)) {
      _controller.value = 1;
    } else if (_controller.status == AnimationStatus.dismissed) {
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
    final qy = context.qy;
    return ExcludeSemantics(
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, _) => CustomPaint(
            painter: _ThreadArtworkPainter(
              elapsedMs:
                  _controller.value * AppMotion.emptyTotalDraw.inMilliseconds,
              accent: qy.accent,
              thread: qy.thread,
            ),
          ),
        ),
      ),
    );
  }
}

class _ThreadArtworkPainter extends CustomPainter {
  const _ThreadArtworkPainter({
    required this.elapsedMs,
    required this.accent,
    required this.thread,
  });

  final double elapsedMs;
  final Color accent;
  final Color thread;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 170;
    final sy = size.height / 110;

    // 严格对应 Prototype viewBox="0 0 170 110" 两条路径与圆结坐标。
    final leftPath = Path()
      ..moveTo(2 * sx, 4 * sy)
      ..cubicTo(72 * sx, 4 * sy, 26 * sx, 96 * sy, 112 * sx, 96 * sy);

    final rightPath = Path()
      ..moveTo(124 * sx, 96 * sy)
      ..cubicTo(140 * sx, 96 * sy, 150 * sx, 90 * sy, 160 * sx, 80 * sy);

    final accentPaint = Paint()
      ..color = accent
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final threadPaint = Paint()
      ..color = thread
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    void drawPartial(Path path, Paint paint, double frac) {
      if (frac <= 0) return;
      for (final metric in path.computeMetrics()) {
        canvas.drawPath(
          metric.extractPath(0, metric.length * frac.clamp(0.0, 1.0)),
          paint,
        );
      }
    }

    final leftRaw = (elapsedMs / AppMotion.emptyThreadDraw.inMilliseconds)
        .clamp(0.0, 1.0);
    drawPartial(
      leftPath,
      accentPaint,
      AppMotion.lineOutCurve.transform(leftRaw),
    );

    final rightStart = AppMotion.emptyRightDelay.inMilliseconds;
    final rightRaw =
        ((elapsedMs - rightStart) / AppMotion.emptyRightDraw.inMilliseconds)
            .clamp(0.0, 1.0);
    if (rightRaw > 0) {
      drawPartial(
        rightPath,
        threadPaint,
        AppMotion.lineOutCurve.transform(rightRaw),
      );
    }

    final knotStart = AppMotion.emptyKnotDelay.inMilliseconds;
    final knotRaw = ((elapsedMs - knotStart) / AppMotion.knotPop.inMilliseconds)
        .clamp(0.0, 1.0);
    if (knotRaw > 0) {
      final scale = 0.2 + 0.8 * AppMotion.bounceCurve.transform(knotRaw);
      final alpha = Curves.easeOut.transform((knotRaw * 2.5).clamp(0.0, 1.0));
      final center = Offset(118 * sx, 96 * sy);
      canvas.drawCircle(
        center,
        6 * ((sx + sy) / 2) * scale,
        Paint()..color = accent.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_ThreadArtworkPainter old) =>
      old.elapsedMs != elapsedMs ||
      old.accent != accent ||
      old.thread != thread;
}

/// 1.6s 线性微光文字（思考中 / 查阅进行中状态文案；默认 accent → shimmerHighlight → accent）。
class QiaoyueShimmerText extends StatefulWidget {
  const QiaoyueShimmerText(
    this.text, {
    required this.style,
    super.key,
    this.baseColor,
    this.highlightColor,
  });

  final String text;
  final TextStyle style;
  final Color? baseColor;
  final Color? highlightColor;

  @override
  State<QiaoyueShimmerText> createState() => _QiaoyueShimmerTextState();
}

class _QiaoyueShimmerTextState extends State<QiaoyueShimmerText>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: AppMotion.shimmer,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context) || !TickerMode.valuesOf(context).enabled) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final base = widget.baseColor ?? qy.accent;
    final hi = widget.highlightColor ?? qy.shimmerHighlight;
    if (AppMotion.reduce(context)) {
      return Text(widget.text, style: widget.style.copyWith(color: base));
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, child) {
          // 对齐原型 .shim: background-size 260% 100%, 38% -> 50% -> 62% 从右向左扫光。
          final center = 1.6 - _controller.value * 3.2;
          return ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) => LinearGradient(
              begin: Alignment(center - 0.55, 0),
              end: Alignment(center + 0.55, 0),
              stops: const [0.0, 0.5, 1.0],
              colors: [base, hi, base],
            ).createShader(bounds),
            child: child,
          );
        },
        child: Text(widget.text, style: widget.style.copyWith(color: base)),
      ),
    );
  }
}

/// 工具运行中的 3 条横向骨架条（12dp 高、圆角 8、宽 92%/82%/64%，1.3s 扫光）。
class QiaoyueSkeletonBars extends StatefulWidget {
  const QiaoyueSkeletonBars({super.key, this.lines = 3});

  final int lines;

  @override
  State<QiaoyueSkeletonBars> createState() => _QiaoyueSkeletonBarsState();
}

class _QiaoyueSkeletonBarsState extends State<QiaoyueSkeletonBars>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: AppMotion.skeleton,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context) || !TickerMode.valuesOf(context).enabled) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    const widths = [0.92, 0.82, 0.64];
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < widget.lines; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: widths[i % widths.length],
                child: Container(
                  height: 12,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.tagAll,
                    color: reduced ? qy.code : null,
                    gradient: reduced
                        ? null
                        : LinearGradient(
                            begin: Alignment(-1.5 + _controller.value * 3, 0),
                            end: Alignment(-0.5 + _controller.value * 3, 0),
                            colors: [qy.code, qy.track, qy.code],
                          ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 巧月标准确认弹窗（删除确认、放弃更改确认）。
Future<bool> showQiaoyueConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool danger = false,
  bool outlinedDanger = false,
}) async {
  final result = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AppDialog(
      title: title,
      content: Text(
        message,
        style: TextStyle(
          fontSize: 14,
          height: 22 / 14,
          color: dialogContext.qy.ink2,
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          style: AppControlStyle.secondaryOutlined(dialogContext),
          child: Text(cancelLabel),
        ),
        if (danger && outlinedDanger)
          OutlinedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: AppControlStyle.secondaryOutlined(
              dialogContext,
              danger: true,
            ),
            child: Text(confirmLabel),
          )
        else
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: danger
                ? AppControlStyle.dangerPrimary(dialogContext)
                : AppControlStyle.inkPrimary(dialogContext),
            child: Text(confirmLabel),
          ),
      ],
    ),
  );
  return result == true;
}
