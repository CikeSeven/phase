import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../chat/chat_controller.dart';
import 'resolved_tool_card.dart';
import 'run_recovery_controller.dart';

class RunRecoveryPage extends ConsumerStatefulWidget {
  const RunRecoveryPage({super.key});

  @override
  ConsumerState<RunRecoveryPage> createState() => _RunRecoveryPageState();
}

class _RunRecoveryPageState extends ConsumerState<RunRecoveryPage> {
  bool _working = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(runRecoveryControllerProvider.notifier)
            .initialize()
            .catchError((Object _) {}),
      );
    });
  }

  Future<void> _stop(String id) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await ref.read(runRecoveryControllerProvider.notifier).stop(id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '停止任务失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _resume(RecoveredRun entry) {
    if (_working) return;
    setState(() => _working = true);
    final messenger = ScaffoldMessenger.of(context);
    final future = ref
        .read(chatControllerProvider.notifier)
        .resumeRun(entry.run.id);
    context.pop();
    unawaited(
      future.catchError((Object error) {
        if (messenger.mounted) {
          messenger.showSnackBar(
            buildAppSnackBar(
              content: Text(error is Failure ? error.userMessage : '继续任务失败'),
            ),
          );
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entries = ref.watch(runRecoveryControllerProvider);
    return AppScaffold(
      title: '中断任务',
      body: entries.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: LucideIcons.circleAlert,
          title: '无法读取中断任务',
          message: error is Failure ? error.userMessage : '暂不继续执行动作，可重试读取。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => unawaited(
              ref
                  .read(runRecoveryControllerProvider.notifier)
                  .refresh()
                  .catchError((Object _) {}),
            ),
            icon: const Icon(LucideIcons.rotateCw, size: 16),
            label: const Text('重试'),
          ),
        ),
        data: (items) => items.isEmpty
            ? const AppEmptyState(
                title: '没有待处理的中断任务',
                message: '已保存的执行结果不会自动重做。',
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final entry = items[index];
                  return Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: qy.surface,
                      borderRadius: AppRadius.panelAll,
                      border: Border.all(color: qy.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          entry.title,
                          style: QiaoyueTypography.serif(
                            fontSize: 16,
                            height: 24,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '任务已中断。继续后由 AI 处理已有结果，不会自动重发已派发的动作。',
                          style: TextStyle(
                            fontSize: 13,
                            height: 19 / 13,
                            color: qy.ink2,
                          ),
                        ),
                        for (final call in entry.calls) ...[
                          const SizedBox(height: 10),
                          ResolvedToolCard(record: call),
                        ],
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              key: ValueKey('stop-run-${entry.run.id}'),
                              style: AppControlStyle.secondaryOutlined(
                                context,
                                compact: true,
                              ),
                              onPressed: _working
                                  ? null
                                  : () => _stop(entry.run.id),
                              child: const Text('停止任务'),
                            ),
                            FilledButton(
                              key: ValueKey('resume-run-${entry.run.id}'),
                              style: AppControlStyle.inkPrimary(
                                context,
                                compact: true,
                              ),
                              onPressed: _working ? null : () => _resume(entry),
                              child: const Text('继续任务'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}
