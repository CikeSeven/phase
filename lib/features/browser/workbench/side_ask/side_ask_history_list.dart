import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_loading_indicator.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../../../data/models/side_ask.dart';
import '../../../../data/repositories/side_ask_repository.dart';
import '../workbench_controller.dart';
import '../workbench_placeholder_tabs.dart';
import 'side_ask_controller.dart';
import '../../../../core/widgets/icons/icons.dart';

/// 新建侧问尚未发送消息时展示的「当前会话侧问列表」。
class SideAskHistoryList extends ConsumerWidget {
  const SideAskHistoryList({
    required this.conversationId,
    required this.onSelectThread,
    required this.onDeleteThread,
    super.key,
  });

  final String conversationId;
  final ValueChanged<SideAskThread> onSelectThread;
  final ValueChanged<SideAskThread> onDeleteThread;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    if (conversationId == draftWorkbenchOwnerId) {
      return const _SideAskEmptyState();
    }

    final threadsAsync = ref.watch(sideAskThreadsProvider(conversationId));

    return threadsAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (error, _) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            QiaoyueIcon(QiaoyueIcons.error, size: 22, color: qy.err),
            const SizedBox(height: 10),
            Text(
              '读取侧问列表失败',
              style: QiaoyueTypography.serif(
                fontSize: 18,
                height: 24,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '请稍后重试，或直接在下方开始一条新侧问。',
              style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
            ),
          ],
        ),
      ),
      data: (threads) {
        if (threads.isEmpty) {
          return const _SideAskEmptyState();
        }
        return ListView(
          key: const ValueKey('workbench-sideask-history-list'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          children: [
            QiaoyueSectionHeader(
              title: '当前会话的侧问',
              trailing: Text(
                '${threads.length} 条',
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 18,
                  color: qy.ink2,
                ),
              ),
            ),
            const SizedBox(height: 8),
            QiaoyueGroupedCard(
              dividerIndent: 62,
              children: [
                for (final thread in threads)
                  _SideAskHistoryRow(
                    thread: thread,
                    onTap: () => onSelectThread(thread),
                    onDelete: () => onDeleteThread(thread),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _SideAskHistoryRow extends ConsumerWidget {
  const _SideAskHistoryRow({
    required this.thread,
    required this.onTap,
    required this.onDelete,
  });

  final SideAskThread thread;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final streaming = ref.watch(
      sideAskControllerProvider.select((map) => map.containsKey(thread.id)),
    );
    final preview = thread.lastPreview.trim();
    final timeLabel = _formatSideAskTime(thread.updatedAt);
    final subtitle = streaming
        ? '正在回复…'
        : (preview.isNotEmpty ? preview : timeLabel);

    return QiaoyueSettingsRow(
      key: ValueKey('sideask-history-${thread.id}'),
      title: thread.title,
      subtitle: subtitle,
      showChevron: false,
      leading: ExcludeSemantics(
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: streaming ? qy.halo : qy.user,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: QiaoyueIcon(
            QiaoyueIcons.sideAsk,
            size: 18,
            color: streaming ? qy.accent : qy.ink,
          ),
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (preview.isNotEmpty && !streaming)
            Text(
              timeLabel,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          const SizedBox(width: 2),
          Semantics(
            button: true,
            label: '删除侧问',
            child: Tooltip(
              message: '删除侧问',
              child: InkWell(
                key: ValueKey('sideask-delete-${thread.id}'),
                borderRadius: BorderRadius.circular(10),
                onTap: onDelete,
                child: SizedBox(
                  width: 36,
                  height: 44,
                  child: Center(
                    child: QiaoyueIcon(
                      QiaoyueIcons.delete,
                      size: 16,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _SideAskEmptyState extends StatelessWidget {
  const _SideAskEmptyState();

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return SingleChildScrollView(
      key: const ValueKey('workbench-sideask-empty'),
      padding: const EdgeInsets.fromLTRB(32, 64, 32, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WorkbenchSilkThreadIllustration(
            threadColor: qy.thread,
            accentColor: qy.accent,
            bgColor: qy.bg,
            hollowNode: true,
          ),
          const SizedBox(height: 20),
          Text(
            '当前会话暂无侧问',
            style: QiaoyueTypography.serif(
              fontSize: 20,
              height: 28,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '在下方直接输入问题，独立追问且不会打断或写入主对话。',
            style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
          ),
        ],
      ),
    );
  }
}

String _formatSideAskTime(DateTime timestamp) {
  final now = DateTime.now();
  final diff = now.difference(timestamp);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (now.year == timestamp.year &&
      now.month == timestamp.month &&
      now.day == timestamp.day) {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }
  final mm = timestamp.month.toString().padLeft(2, '0');
  final dd = timestamp.day.toString().padLeft(2, '0');
  return '$mm/$dd';
}
