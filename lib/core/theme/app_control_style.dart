import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'qiaoyue_colors.dart';

/// 巧月风格按钮尺寸、圆角与语义色工厂。
///
/// 常规主按钮用墨（Ink），确认操作用茜（Madder），危险操作用赭（Ochre）。
abstract final class AppControlStyle {
  static const touchTarget = 48.0;
  static const mediumHeight = 48.0;
  static const compactHeight = 44.0;

  static final medium = ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(touchTarget, mediumHeight)),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: AppSpacing.l, vertical: AppSpacing.m),
    ),
    shape: shape(),
    elevation: const WidgetStatePropertyAll(0),
    animationDuration: AppMotion.effects,
  );

  static final compact = ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(
      Size(compactHeight, compactHeight),
    ),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s),
    ),
    shape: shape(compact: true),
    elevation: const WidgetStatePropertyAll(0),
    animationDuration: AppMotion.effects,
  );

  /// 巧月按钮使用固定克制圆角 `12`，按下只做颜色反馈，不发生胶囊/方形形变。
  static WidgetStateProperty<OutlinedBorder> shape({
    bool compact = false,
    bool active = false,
  }) => const WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
  );

  /// 常规主按钮：墨底 + 墨上文字。
  static ButtonStyle inkPrimary(BuildContext context, {bool compact = false}) {
    final qy = context.qy;
    return (compact ? AppControlStyle.compact : AppControlStyle.medium)
        .copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disBg;
            if (states.contains(WidgetState.pressed)) {
              return qy.inkBtn.withValues(alpha: 0.88);
            }
            return qy.inkBtn;
          }),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.onInkBtn,
          ),
        );
  }

  /// 确认主按钮（仅用于「允许一次 / 允许本轮操作」等确认 CTA）：茜底 + 茜上文字。
  static ButtonStyle madderConfirm(
    BuildContext context, {
    bool compact = false,
  }) {
    final qy = context.qy;
    return (compact ? AppControlStyle.compact : AppControlStyle.medium)
        .copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disBg;
            if (states.contains(WidgetState.pressed)) {
              return qy.accent.withValues(alpha: 0.88);
            }
            return qy.accent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.onAccent,
          ),
        );
  }

  /// 危险操作确认按钮（删除 / 卸载）：赭底 + 对比前景文字。
  static ButtonStyle dangerPrimary(
    BuildContext context, {
    bool compact = false,
  }) {
    final qy = context.qy;
    return (compact ? AppControlStyle.compact : AppControlStyle.medium)
        .copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disBg;
            if (states.contains(WidgetState.pressed)) {
              return qy.err.withValues(alpha: 0.88);
            }
            return qy.err;
          }),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.onInkBtn,
          ),
        );
  }

  /// 次要描边按钮：透明底 + `outline`（或危险态 `errBorder`）描边。
  static ButtonStyle secondaryOutlined(
    BuildContext context, {
    bool compact = false,
    bool danger = false,
  }) {
    final qy = context.qy;
    return (compact ? AppControlStyle.compact : AppControlStyle.medium)
        .copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return danger ? qy.errBg : qy.code;
            }
            return Colors.transparent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disFg;
            return danger ? qy.err : qy.ink;
          }),
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return BorderSide(color: qy.line);
            }
            return BorderSide(color: danger ? qy.errBorder : qy.outline);
          }),
        );
  }
}
