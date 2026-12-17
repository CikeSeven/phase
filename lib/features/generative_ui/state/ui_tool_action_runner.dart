import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/id.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../../chat/chat_providers.dart';
import '../../chat/tool_confirmation_sheet.dart';
import '../../tools/tool.dart';
import '../../tools/tool_executor.dart';
import '../models/ui_action.dart';
import 'ui_block_controller.dart';

/// 界面内受控工具调用执行器（严格对齐设计稿规范 07 与 Issue #43 §7）。
///
/// 职责边界：
/// - 输入：[UiToolInvocationRequest]、宿主 [WidgetRef] 与 [BuildContext]
/// - 输出：[UiToolInvocationResult]，准确区分待确认、执行中、成功、失败、拒绝、取消、超时
/// - 约束：所有界面发起的工具调用必须经宿主机审与 [ToolConfirmationSheet] 单次确认，
///   展示「来自『X』界面」来源行且不复用跨次授权。
Future<UiToolInvocationResult> executeGenerativeUiToolAction({
  required BuildContext context,
  required WidgetRef ref,
  required UiToolInvocationRequest request,
  required void Function(
    UiToolActionPhase phase, {
    String? summary,
    List<UiToolItemState>? items,
  })
  onProgress,
  required void Function(VoidCallback cancel) registerCancel,
}) async {
  final registry = ref.read(toolRegistryProvider);
  final tool = registry.byName(request.toolName);
  if (tool == null) {
    return UiToolInvocationResult(
      phase: UiToolActionPhase.failed,
      summary: '工具不可用',
      errorMessage: '未找到已注册工具 ${request.toolName}',
    );
  }

  final cancellation = RunCancellation();
  registerCancel(cancellation.cancel);

  final args = Map<String, dynamic>.from(request.arguments);
  final summaryText = tool.describeAction(args);
  final now = DateTime.now();
  final callId = generateId();

  final record = ToolCallRecord(
    id: callId,
    runId: 'ui-${request.blockId}',
    assistantMessageId: request.messageId,
    toolName: request.toolName,
    arguments: args,
    target: summaryText,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.ask,
    status: ToolCallStatus.awaitingConfirmation,
    confirmationRequestedAt: now,
    confirmationExpiresAt: now.add(ToolCallRepository.confirmationTimeout),
    createdAt: now,
  );

  if (!context.mounted) {
    return const UiToolInvocationResult(
      phase: UiToolActionPhase.cancelled,
      summary: '已取消',
    );
  }

  // 1. 界面内触发的工具调用一律经宿主确认底板并锁定单次授权
  final outcome = await showToolConfirmationSheet(
    context,
    ToolConfirmationRequest(
      record: record,
      summary: summaryText,
      policy: ToolPolicy.ask,
      expiresAt: record.confirmationExpiresAt,
      applicationOperationsForRun: false,
    ),
    originUiTitle: request.uiTitle,
  );

  if (cancellation.isCancelled) {
    return const UiToolInvocationResult(
      phase: UiToolActionPhase.cancelled,
      summary: '已取消',
    );
  }

  switch (outcome) {
    case ToolConfirmationOutcome.reject:
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.rejected,
        summary: '已拒绝',
      );
    case ToolConfirmationOutcome.stopTask:
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.cancelled,
        summary: '已取消',
      );
    case ToolConfirmationOutcome.expired:
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.timedOut,
        summary: '确认超时',
      );
    case ToolConfirmationOutcome.allowOnce:
    case ToolConfirmationOutcome.allowApplicationOperationsForRun:
      break;
  }

  // 2. 进入执行阶段
  onProgress(UiToolActionPhase.running, summary: '执行中 · $summaryText');

  try {
    final storage = await ref.read(artifactStorageProvider.future);
    final convRepo = await ref.read(conversationRepositoryProvider.future);
    final attachments = await convRepo.availableAttachmentsFor(
      request.conversationId,
    );
    final thread = await convRepo.getThread(request.conversationId);

    final toolContext = ToolContext(
      conversationId: request.conversationId,
      runId: 'ui-${request.blockId}',
      toolCallId: callId,
      storage: storage,
      attachments: attachments,
      workspaceDirectory: thread?.conversation.workingDirectory ?? '',
      confirmed: true,
    );

    final result = await tool.execute(
      args,
      toolContext,
      cancellation,
      onProgress: (update) {
        final msg = update.trim();
        onProgress(
          UiToolActionPhase.running,
          summary: msg.isEmpty ? '执行中 · $summaryText' : msg,
        );
      },
    );

    if (result.cancelled || cancellation.isCancelled) {
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.cancelled,
        summary: '已取消',
      );
    }
    if (!result.ok) {
      return UiToolInvocationResult(
        phase: UiToolActionPhase.failed,
        summary: '执行失败',
        errorMessage: result.content,
        toolCallId: callId,
      );
    }
    return UiToolInvocationResult(
      phase: UiToolActionPhase.succeeded,
      summary: '已完成 · $summaryText',
      resultText: result.content,
      toolCallId: callId,
    );
  } on ToolCancelled {
    return const UiToolInvocationResult(
      phase: UiToolActionPhase.cancelled,
      summary: '已取消',
    );
  } on Exception catch (e) {
    return UiToolInvocationResult(
      phase: UiToolActionPhase.failed,
      summary: '执行失败',
      errorMessage: e.toString(),
      toolCallId: callId,
    );
  }
}
