import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/chat_message.dart';
import 'chat_selection_area.dart';
import 'qiaoyue_thread_rail.dart';

/// 巧月宿主通知 / 失败横幅：与丝线正文左缘对齐，失败态使用赭底与虚线结。
class SystemMessageBubble extends StatelessWidget {
  const SystemMessageBubble({required this.message, super.key});

  final ChatMessage message;

  String get _text {
    final text = message.text;
    if (message.status != MessageStatus.failed) return text;
    final prefix = RegExp(r'^(?:请求失败（第 \d+ 次）：|模型请求失败：)').firstMatch(text);
    if (prefix == null) return text;
    final body = text.substring(prefix.end).trim();
    try {
      final decoded = jsonDecode(body);
      if (decoded case {'error': {'message': final String value}}) {
        return value;
      }
      if (decoded case {'message': final String value}) return value;
      if (decoded case {'error': final String value}) return value;
      if (decoded is Map || decoded is List) return '请求失败';
    } on FormatException {
      // 保留普通错误文本。
    }
    return body;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final failed = message.status == MessageStatus.failed;
    final foreground = failed ? qy.err : qy.ink2;

    final card = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: failed ? qy.errBg : qy.code,
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: failed ? qy.errBorder : qy.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              failed ? LucideIcons.circleAlert : LucideIcons.info,
              size: 16,
              color: foreground,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ChatSelectionArea(
              child: Text(
                _text,
                style: TextStyle(
                  fontSize: 13,
                  height: 19 / 13,
                  color: failed ? qy.err : qy.ink3,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return SizeChangedLayoutNotifier(
      child: Semantics(
        container: true,
        liveRegion: failed,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.xs,
            AppSpacing.page,
            AppSpacing.s,
          ),
          child: failed
              ? QiaoyueThreadRow(
                  topLine: QiaoyueLineTone.dashed,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.retryDashed,
                  knotY: 22,
                  child: card,
                )
              : Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.rail),
                  child: card,
                ),
        ),
      ),
    );
  }
}
