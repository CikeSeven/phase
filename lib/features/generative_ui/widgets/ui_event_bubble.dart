import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/message_part.dart';

/// 渲染用户消息中的结构化界面事件（`submit`、`toolFeedback`、`stateSnapshot`）。
class UiEventPartView extends StatelessWidget {
  const UiEventPartView({required this.part, super.key});

  final UiEventPart part;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    switch (part.kind) {
      case UiEventKind.submit:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                QiaoyueIcon(QiaoyueIcons.widget, size: 14, color: qy.ink2),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '提交「${part.title}」',
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            if (part.fields.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (var i = 0; i < part.fields.length; i++) ...[
                if (i > 0) const QiaoyueDashedDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        part.fields[i].label,
                        style: TextStyle(
                          fontSize: 12,
                          height: 17 / 12,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          part.fields[i].value,
                          textAlign: TextAlign.end,
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 17,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        );

      case UiEventKind.toolFeedback:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                QiaoyueIcon(QiaoyueIcons.tool, size: 14, color: qy.ink2),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '同步「${part.title}」结果',
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            if (part.summary.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                part.summary.trim(),
                style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink3),
              ),
            ],
          ],
        );

      case UiEventKind.followup:
        return Text(
          part.summary,
          style: TextStyle(fontSize: 15, height: 22 / 15, color: qy.ink),
        );

      case UiEventKind.stateSnapshot:
        return _UiFrozenSnapshotBadge(part: part);
    }
  }
}

/// 用户消息底部的可点击「已附带冻结快照」附注（规范 08 / 场景 ⑫）。
class _UiFrozenSnapshotBadge extends StatelessWidget {
  const _UiFrozenSnapshotBadge({required this.part});
  final UiEventPart part;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final label = part.title.isNotEmpty ? '已附带：${part.title}' : '已附带界面状态';

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _showSnapshotSheet(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              QiaoyueIcon(QiaoyueIcons.widget, size: 12, color: qy.ink2),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 16 / 11,
                    color: qy.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              QiaoyueIcon(QiaoyueIcons.chevronRight, size: 11, color: qy.ink2),
            ],
          ),
        ),
      ),
    );
  }

  void _showSnapshotSheet(BuildContext context) {
    final qy = context.qy;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      sheetAnimationStyle: AppMotion.sheetStyle(context),
      builder: (_) => AppSheet(
        title: '发送时冻结的界面状态',
        subtitle: part.title.isEmpty ? null : part.title,
        scrollableChild: false,
        fitContent: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (part.fields.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: qy.bg,
                  borderRadius: AppRadius.controlAll,
                  border: Border.all(color: qy.line),
                ),
                child: Column(
                  children: [
                    for (var i = 0; i < part.fields.length; i++) ...[
                      if (i > 0) const QiaoyueDashedDivider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                part.fields[i].label,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 18 / 13,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 3,
                              child: Text(
                                part.fields[i].value,
                                textAlign: TextAlign.end,
                                style: QiaoyueTypography.mono(
                                  fontSize: 13,
                                  height: 18,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              )
            else if (part.summary.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.controlAll,
                  border: Border.all(color: qy.line),
                ),
                child: Text(
                  part.summary,
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 18,
                    color: qy.ink,
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
