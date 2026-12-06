import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// GitHub 风格 Callout / Alert 类型。
enum ChatAlertType {
  note,
  tip,
  important,
  warning,
  caution;

  static ChatAlertType fromString(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'tip':
        return ChatAlertType.tip;
      case 'important':
        return ChatAlertType.important;
      case 'warning':
        return ChatAlertType.warning;
      case 'caution' || 'danger' || 'error':
        return ChatAlertType.caution;
      case 'note' || 'info':
      default:
        return ChatAlertType.note;
    }
  }

  String get defaultTitle => switch (this) {
    ChatAlertType.note => '说明',
    ChatAlertType.tip => '提示',
    ChatAlertType.important => '重点',
    ChatAlertType.warning => '警告',
    ChatAlertType.caution => '注意',
  };

  IconData get icon => switch (this) {
    ChatAlertType.note => LucideIcons.info,
    ChatAlertType.tip => LucideIcons.lightbulb,
    ChatAlertType.important => LucideIcons.sparkles,
    ChatAlertType.warning => LucideIcons.triangleAlert,
    ChatAlertType.caution => LucideIcons.shieldAlert,
  };

  Color resolveColor(BuildContext context) {
    final qy = context.qy;
    return switch (this) {
      ChatAlertType.note => qy.ink,
      ChatAlertType.tip => qy.ready,
      ChatAlertType.important => qy.accent,
      ChatAlertType.warning => qy.err,
      ChatAlertType.caution => qy.err,
    };
  }
}

/// 巧月 Callout 提示卡片：实色底 + `1dp` 描边，不做左侧彩条。
class ChatMarkdownAlert extends StatelessWidget {
  const ChatMarkdownAlert({
    required this.type,
    this.title,
    this.titleWidget,
    this.body,
    super.key,
  });

  final ChatAlertType type;
  final String? title;
  final Widget? titleWidget;
  final Widget? body;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final fg = type.resolveColor(context);
    final (bg, border) = switch (type) {
      ChatAlertType.warning ||
      ChatAlertType.caution => (qy.errBg, qy.errBorder),
      ChatAlertType.tip => (qy.readyBg, qy.line),
      ChatAlertType.important => (qy.halo, qy.line),
      ChatAlertType.note => (qy.code, qy.line),
    };
    final displayTitle = (title != null && title!.trim().isNotEmpty)
        ? title!.trim()
        : type.defaultTitle;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: border),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: AppSpacing.m,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(type.icon, size: 16, color: fg),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child:
                      titleWidget ??
                      Text(
                        displayTitle,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                ),
              ],
            ),
            if (body != null) ...[const SizedBox(height: 6), body!],
          ],
        ),
      ),
    );
  }
}

/// 巧月引用块：极简丝线竖边与克制留白。
class ChatMarkdownQuote extends StatelessWidget {
  const ChatMarkdownQuote({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: qy.thread, width: 2)),
        ),
        padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
        child: child,
      ),
    );
  }
}
