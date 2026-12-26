import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../chat/tool_artifact_viewer.dart';
import 'resolved_tool_card.dart';
import '../../core/widgets/icons/icons.dart';

/// 一个会话的执行记录：按时间列出工具调用、决定与结果。
class ToolRecordsPage extends ConsumerStatefulWidget {
  const ToolRecordsPage({required this.conversationId, super.key});

  final String conversationId;

  @override
  ConsumerState<ToolRecordsPage> createState() => _ToolRecordsPageState();
}

class _ToolRecordsPageState extends ConsumerState<ToolRecordsPage> {
  late Future<
    (List<ToolCallRecord>, Map<String, Attachment>, Map<String, AgentRun>)
  >
  _load;

  @override
  void initState() {
    super.initState();
    _load = _loadRecords();
  }

  Future<(List<ToolCallRecord>, Map<String, Attachment>, Map<String, AgentRun>)>
  _loadRecords() async {
    final conversations = await ref.read(conversationRepositoryProvider.future);
    final runRepo = await ref.read(agentRunRepositoryProvider.future);
    final repository = await ref.read(toolCallRepositoryProvider.future);
    final attachments = await conversations.availableAttachmentsFor(
      widget.conversationId,
    );
    final conversationRuns = await runRepo.listByConversation(
      widget.conversationId,
    );
    final runById = {for (final run in conversationRuns) run.id: run};
    final runIds = <String>{
      ...runById.keys,
      ...await _runIdsFromMessages(conversations),
    };
    final records = <ToolCallRecord>[];
    for (final runId in runIds) {
      records.addAll(await repository.getByRun(runId));
    }
    records.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return (records, {for (final item in attachments) item.id: item}, runById);
  }

  Future<List<String>> _runIdsFromMessages(
    ConversationRepository conversations,
  ) async {
    final thread = await conversations.getThread(widget.conversationId);
    if (thread == null) return const [];
    final runIds = <String>{};
    for (final message in thread.messages) {
      final runId = message.runId;
      if (runId != null) runIds.add(runId);
    }
    return runIds.toList();
  }

  String _runHeaderTitle(String runId, Map<String, AgentRun> runById) {
    final run = runById[runId];
    if (run != null && run.isChildRun) {
      final roleLabel = switch (run.agentId) {
        'explore' => '只读调研',
        'research' => '网页调研',
        'worker' => '通用执行',
        _ => '子任务',
      };
      return '子任务 · $roleLabel（$runId）';
    }
    return '运行 $runId';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppScaffold(
      title: '执行记录',
      subtitle: '本会话的工具调用、决定与结果',
      actions: [
        IconButton(
          tooltip: '刷新',
          onPressed: () => setState(() => _load = _loadRecords()),
          icon: const QiaoyueIcon(QiaoyueIcons.refresh),
        ),
      ],
      body: FutureBuilder(
        future: _load,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            final error = snapshot.error;
            return AppEmptyState(
              icon: QiaoyueIcons.error,
              title: '无法读取记录',
              message: error is Failure ? error.userMessage : '读取失败。',
            );
          }
          if (!snapshot.hasData) {
            return const Center(
              child: AppLoadingIndicator(semanticsLabel: '正在读取记录'),
            );
          }
          final (records, attachments, runById) = snapshot.data!;
          if (records.isEmpty) {
            return const AppEmptyState(
              title: '还没有执行记录',
              message: '当模型调用工具时，这里会按顺序记录每一次动作与结果。',
            );
          }
          return ListView.builder(
            key: const ValueKey('tool-records-list'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            itemCount: records.length,
            itemBuilder: (context, index) {
              final record = records[index];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (index == 0 || !_sameRun(records[index - 1], record)) ...[
                    if (index > 0) const SizedBox(height: 16),
                    QiaoyueSectionHeader(
                      title: _runHeaderTitle(record.runId, runById),
                      trailing: Text(
                        _formatTime(record.createdAt),
                        style: TextStyle(
                          fontSize: 12,
                          color: qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ResolvedToolCard(
                      record: record,
                      artifacts: [
                        for (final id in record.artifacts)
                          if (attachments[id] != null) attachments[id]!,
                      ],
                      conversationAttachments: attachments,
                      onOpenArtifact: (attachment) =>
                          showToolArtifact(context, attachment),
                      onOpenImage: (attachment, tag) =>
                          showToolArtifact(context, attachment, heroTag: tag),
                      onOpenGallery: (images, index, vm) =>
                          showToolArtifactGallery(
                            context,
                            images,
                            initialIndex: index,
                            viewModel: vm,
                          ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  bool _sameRun(ToolCallRecord a, ToolCallRecord b) => a.runId == b.runId;

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.month}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }
}
