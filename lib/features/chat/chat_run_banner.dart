import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../execution/execution_controller.dart';
import '../tools/run_recovery_controller.dart';
import 'chat_controller.dart';
import 'tool_confirmation_host.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月运行状态条：待确认（茜）、等待人工接管（墨/surface）、中断任务（赭）。
class ChatRunBanner extends ConsumerWidget {
  const ChatRunBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final summarizing = ref.watch(
      chatControllerProvider.select((state) => state.summarizing),
    );
    final recovery = ref.watch(runRecoveryControllerProvider);
    final count = recovery.value?.length ?? 0;
    final execution = ref.watch(
      executionControllerProvider.select(
        (state) => (
          confirmation: state.confirmation,
          userAction: state.userAction,
          activeQuestion: state.activeQuestion,
        ),
      ),
    );
    final pending = execution.confirmation;
    final userAction = execution.userAction;
    final pendingQuestion = execution.activeQuestion;
    final confirmActions = ToolConfirmationHost.actionsOf(context);
    final inlineCardVisible =
        pending != null &&
        (confirmActions?.isCardVisible(pending.record.id) ?? false);
    final canConfirm =
        pending != null && confirmActions != null && !inlineCardVisible;
    final inlineQuestionVisible =
        pendingQuestion != null &&
        (confirmActions?.isQuestionCardVisible?.call(
              pendingQuestion.toolCallId,
            ) ??
            false);
    final canAnswerQuestion =
        pendingQuestion != null &&
        confirmActions?.openQuestionSheet != null &&
        !inlineQuestionVisible;
    if (count == 0 &&
        !recovery.hasError &&
        !canConfirm &&
        !canAnswerQuestion &&
        userAction == null &&
        !summarizing) {
      return const SizedBox.shrink();
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.xs,
            AppSpacing.page,
            AppSpacing.s,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (userAction != null)
                Semantics(
                  liveRegion: true,
                  child: Container(
                    key: const ValueKey('waiting-for-user'),
                    margin: const EdgeInsets.only(bottom: AppSpacing.s),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: qy.surface,
                      borderRadius: AppRadius.cardAll,
                      border: Border.all(color: qy.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            QiaoyueIcon(
                              QiaoyueIcons.waitForUser,
                              size: 15,
                              color: qy.accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '等待操作 · 已暂停',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: qy.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 96),
                          child: SingleChildScrollView(
                            child: Text(
                              userAction.prompt,
                              style: TextStyle(
                                fontSize: 13,
                                height: 19 / 13,
                                color: qy.ink3,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          key: const ValueKey('continue-user-action'),
                          style: AppControlStyle.inkPrimary(
                            context,
                            compact: true,
                          ),
                          icon: const QiaoyueIcon(
                            QiaoyueIcons.resume,
                            size: 15,
                          ),
                          label: const Text('继续，让相月接管'),
                          onPressed: () => ref
                              .read(executionControllerProvider.notifier)
                              .continueRun(
                                userAction.runId,
                                userAction.toolCallId,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (summarizing)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: qy.code,
                        borderRadius: AppRadius.tagAll,
                        border: Border.all(color: qy.line),
                      ),
                      child: Text(
                        '正在整理上下文摘要 · 可停止',
                        style: TextStyle(fontSize: 12, color: qy.ink2),
                      ),
                    ),
                  if (canConfirm)
                    FilledButton(
                      key: const ValueKey('reopen-tool-confirmation'),
                      style: AppControlStyle.madderConfirm(
                        context,
                        compact: true,
                      ),
                      onPressed: confirmActions.openSheet,
                      child: const Text('查看待确认动作'),
                    ),
                  if (canAnswerQuestion)
                    FilledButton(
                      key: const ValueKey('reopen-ask-question'),
                      style: AppControlStyle.madderConfirm(
                        context,
                        compact: true,
                      ),
                      onPressed: () => confirmActions!.openQuestionSheet!(
                        pendingQuestion.toolCallId,
                      ),
                      child: const Text('查看待回答问题'),
                    ),
                  if (recovery.hasError)
                    OutlinedButton(
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                        danger: true,
                      ),
                      onPressed: () => context.push('/tasks'),
                      child: const Text('中断任务读取失败 · 重试'),
                    )
                  else if (count > 0)
                    OutlinedButton(
                      key: const ValueKey('open-recovered-runs'),
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ),
                      onPressed: () => context.push('/tasks'),
                      child: Text('查看中断任务（$count）'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
