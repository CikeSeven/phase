import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/model_selection.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../chat/active_conversation.dart';
import '../../chat/chat_operation.dart';
import '../../chat/chat_providers.dart';
import '../../chat/runtime/chat_tool_runtime.dart';
import '../../chat/tool_confirmation_sheet.dart';
import '../../execution/execution_controller.dart';
import '../../tools/tool.dart';
import '../../tools/tool_executor.dart';
import '../../workspace/workspace_file_access.dart';
import '../models/ui_action.dart';
import 'ui_block_controller.dart';

/// 界面内受控工具调用执行器（严格对齐设计稿规范 07 与 Issue #43 §7）。
///
/// 职责边界：
/// - 输入：[UiToolInvocationRequest]、宿主 [WidgetRef] 与 [BuildContext]
/// - 输出：[UiToolInvocationResult]，准确映射待确认、执行中、成功、失败、拒绝、取消、超时
/// - 副作用：通过 [ChatToolRuntimeFactory] 与 [ToolExecutor] 复用统一助手工具范围、
///   权限规则（含显式 `deny` 与确认后权限收紧复检）、schema 参数校验与
///   [ToolCallRecord]/产物持久化，并强制锁定界面来源单次确认。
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
  final cancellation = RunCancellation();
  registerCancel(cancellation.cancel);

  if (!context.mounted) {
    return const UiToolInvocationResult(
      phase: UiToolActionPhase.cancelled,
      summary: '已取消',
    );
  }

  final container = ProviderScope.containerOf(context, listen: false);
  final initialActiveConvId = container
      .read(activeConversationProvider)
      .conversationId;
  bool isOriginStillActive() {
    if (!context.mounted) return false;
    final current = container.read(activeConversationProvider).conversationId;
    if (initialActiveConvId != null) {
      return current == request.conversationId;
    }
    return current == null || current == request.conversationId;
  }

  if (!isOriginStillActive()) {
    cancellation.cancel();
    return const UiToolInvocationResult(
      phase: UiToolActionPhase.cancelled,
      summary: '已取消',
    );
  }

  // 监听会话切换：确认或执行期间切走会话（含回到新建草稿）时立即取消本次界面动作。
  final activeSub = container.listen<ActiveConversationState>(
    activeConversationProvider,
    (previous, next) {
      if (!isOriginStillActive()) {
        cancellation.cancel();
      }
    },
  );

  final operation = ChatOperation();
  WorkspaceLease? workspaceLease;
  ChatToolRuntime? runtime;
  AgentRunRepository? runsRepo;
  AgentRun? uiRun;
  UiToolActionPhase? settledPhase;

  try {
    final convRepo = await ref.read(conversationRepositoryProvider.future);
    final thread = await convRepo.getThread(request.conversationId);
    if (thread == null) {
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.failed,
        summary: '执行失败',
        errorMessage: '会话已不存在',
      );
    }

    final assistantRepo = await ref.read(assistantRepositoryProvider.future);
    await assistantRepo.ensureDefault();
    final assistants = await assistantRepo.getAssistants();
    final assistant = resolveAssistant(
      assistants,
      boundAssistantId: thread.conversation.assistantId,
    );

    final runtimeFactory = await ref.read(
      chatToolRuntimeFactoryProvider.future,
    );
    final storage = await ref.read(artifactStorageProvider.future);
    final activeRunsRepo = await ref.read(agentRunRepositoryProvider.future);
    runsRepo = activeRunsRepo;

    final workspaceId = thread.conversation.workspaceId;
    if (workspaceId != null) {
      workspaceLease = await (await runtimeFactory.loadWorkspaces()).acquire(
        workspaceId,
        workingDirectory: thread.conversation.workingDirectory,
      );
    }

    final skillSnapshots = <SkillSnapshot>[];
    if (assistant != null && assistant.skillIds.isNotEmpty) {
      final skillRepo = await runtimeFactory.loadSkills();
      final installed = await skillRepo.syncFromDisk();
      for (final item in installed) {
        if (item.enabled && assistant.skillIds.contains(item.id)) {
          skillSnapshots.add(item.snapshot);
        }
      }
    }

    final channels = await runtimeFactory.commandSnapshots();
    final personalizationRepo = await ref.read(
      personalizationRepositoryProvider.future,
    );
    final globalSettings = await personalizationRepo.load();
    final effectivePolicy = resolveEffectiveContextPolicy(
      global: globalSettings,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: thread.conversation.isTemporary,
      sessionPolicy: thread.conversation.sessionContextPolicy,
      hasProject: thread.conversation.projectId != null,
    );
    final initialMode = thread.conversation.permissions.mode;
    final catalog = await runtimeFactory.catalog(
      assistantId: assistant?.id,
      inputMessageId: request.messageId,
      memoryScope: assistant?.memoryScope ?? MemoryScope.disabled,
      mode: initialMode,
      conversationMode: thread.conversation.conversationMode,
      supportsTools: true,
      supportsImages: true,
      mcpServerIds: assistant?.mcpServerIds ?? const {},
      skillSnapshots: skillSnapshots,
      workspace: workspaceLease?.snapshot,
      channels: channels,
      conversationId: request.conversationId,
      projectId: thread.conversation.projectId,
      effectivePolicy: effectivePolicy,
      generativeUiEnabled: assistant?.generativeUiEnabled ?? true,
    );

    if (cancellation.isCancelled || !isOriginStillActive()) {
      cancellation.cancel();
      settledPhase = UiToolActionPhase.cancelled;
      return const UiToolInvocationResult(
        phase: UiToolActionPhase.cancelled,
        summary: '已取消',
      );
    }

    // 优先挂接在来源消息的运行下作为子运行，便于异常崩溃后由 recover 自动安静收口。
    String? parentRunId;
    for (final message in thread.messages) {
      if (message.id == request.messageId && message.runId != null) {
        final origin = await activeRunsRepo.getById(message.runId!);
        if (origin != null) {
          parentRunId = origin.id;
        }
        break;
      }
    }

    final now = DateTime.now();
    uiRun = await activeRunsRepo.create(
      AgentRun(
        id: generateId(),
        conversationId: request.conversationId,
        assistantId: assistant?.id,
        parentRunId: parentRunId,
        agentId: 'generative_ui',
        inputMessageId: request.messageId,
        configuration: RunConfiguration(
          mode: initialMode,
          conversationMode: thread.conversation.conversationMode,
          memoryScope: assistant?.memoryScope ?? MemoryScope.disabled,
          effectiveContextPolicy: effectivePolicy,
          projectId: thread.conversation.projectId,
          connection: const RunConnection(
            profileId: 'generative_ui',
            protocol: 'openaiResponses',
            baseUrl: '',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(
            profileId: 'generative_ui',
            modelId: 'generative_ui',
          ),
          systemPrompt: assistant?.systemPrompt ?? '',
          enabledTools: catalog.enabledTools,
          toolSnapshots: catalog.snapshots,
          mcpServers: catalog.mcpServers,
          skills: skillSnapshots,
          workspace: workspaceLease?.snapshot,
          commandChannels: channels,
          toolPolicies: catalog.policies,
          permissionRules: catalog.permissionRules,
          executionScope: runtimeFactory.settings.readExecutionScope(),
          webSearch: catalog.webSearch,
          supportsTools: true,
          supportsImages: true,
          generativeUiEnabled: assistant?.generativeUiEnabled ?? true,
        ),
        status: RunStatus.running,
        createdAt: now,
      ),
    );

    Future<ToolDecision> handleConfirm(
      ToolConfirmationRequest confirmReq,
    ) async {
      if (cancellation.isCancelled || !isOriginStillActive()) {
        cancellation.cancel();
        return ToolDecision.rejected;
      }
      final outcome = await _showCancellableConfirmationSheet(
        context: context,
        request: confirmReq,
        originUiTitle: request.uiTitle,
        cancellation: cancellation,
      );
      if (cancellation.isCancelled || !isOriginStillActive()) {
        cancellation.cancel();
        return ToolDecision.rejected;
      }
      switch (outcome) {
        case ToolConfirmationOutcome.allowOnce:
          return ToolDecision.approved;
        case ToolConfirmationOutcome.allowApplicationOperationsForRun:
          // 界面动作锁定仅本次授权，绝不签发本轮授权。
          return ToolDecision.approved;
        case ToolConfirmationOutcome.reject:
          return ToolDecision.rejected;
        case ToolConfirmationOutcome.expired:
          return ToolDecision.expired;
        case ToolConfirmationOutcome.stopTask:
          cancellation.cancel();
          return ToolDecision.rejected;
      }
    }

    runtime = await runtimeFactory.create(
      run: uiRun,
      execution: ref.read(executionControllerProvider.notifier),
      cancellation: cancellation,
      confirm: handleConfirm,
      waitForUser: (_, _, _) async =>
          throw const OperationFailure('界面内动作不支持转交人工操作'),
      currentPermissionMode: () async {
        final latest = await convRepo.getThread(request.conversationId);
        return latest?.conversation.permissions.mode ?? initialMode;
      },
      onToolExecuting: (tool, args, callId) {
        onProgress(
          UiToolActionPhase.running,
          summary: '执行中 · ${tool.describeAction(args)}',
        );
      },
      manageRunLifecycle: false,
    );

    final attachments = await convRepo.availableAttachmentsFor(
      request.conversationId,
    );
    final activeRuntime = runtime;
    final workspace = uiRun.configuration.workspace;
    final fileAccess = workspace == null
        ? null
        : activeRuntime.workspaces?.files(workspace);

    final uiResult = await runGenerativeUiToolCall(
      executor: activeRuntime.executor,
      registry: activeRuntime.registry,
      enabledTools: uiRun.configuration.enabledTools,
      toolPolicies: uiRun.configuration.toolPolicies,
      runId: uiRun.id,
      resolveChannel: activeRuntime.channelFor,
      attachments: attachments,
      storage: storage,
      workspaceDirectory:
          workspace?.rootPath ?? thread.conversation.workingDirectory ?? '',
      fileAccess: fileAccess,
      request: request,
      cancellation: cancellation,
      onProgress: onProgress,
      registerCancel: registerCancel,
    );
    settledPhase = uiResult.phase;
    return uiResult;
  } on Failure catch (failure) {
    settledPhase = UiToolActionPhase.failed;
    return UiToolInvocationResult(
      phase: UiToolActionPhase.failed,
      summary: '执行失败',
      errorMessage: failure.userMessage,
    );
  } on Exception catch (error) {
    settledPhase = UiToolActionPhase.failed;
    return UiToolInvocationResult(
      phase: UiToolActionPhase.failed,
      summary: '执行失败',
      errorMessage: error.toString(),
    );
  } finally {
    activeSub.close();
    if (runtime != null) {
      await runtime.close(operation);
    }
    if (workspaceLease != null) {
      await operation.cleanup(
        workspaceLease.close,
        failureMessage: '界面工具工作区租约未能释放',
      );
    }
    if (runsRepo != null && uiRun != null) {
      final (runStatus, finishReason) = switch (settledPhase) {
        UiToolActionPhase.succeeded || UiToolActionPhase.partialSuccess => (
          RunStatus.completed,
          RunFinishReason.completed,
        ),
        UiToolActionPhase.cancelled ||
        UiToolActionPhase.rejected ||
        UiToolActionPhase.timedOut => (
          RunStatus.stopped,
          RunFinishReason.cancelled,
        ),
        _ => (RunStatus.failed, RunFinishReason.executionError),
      };
      try {
        await runsRepo.finish(
          uiRun.id,
          status: runStatus,
          finishReason: finishReason,
        );
      } on Object {
        // 收尾写库异常不覆盖本次工具执行结果。
      }
    }
  }
}

/// 纯 Dart 核心入口：经由统一 [ToolExecutor] 执行界面内工具调用并映射为 [UiToolInvocationResult]。
///
/// 供宿主与单元/集成测试共用，确保权限校验、schema 校验、单次确认与调用持久化只有唯一路径。
Future<UiToolInvocationResult> runGenerativeUiToolCall({
  required ToolExecutor executor,
  required ToolRegistry registry,
  required Set<String> enabledTools,
  required Map<String, ToolPolicy> toolPolicies,
  required String runId,
  required ExecutionChannel Function(
    String toolName,
    Map<String, dynamic> arguments,
  )
  resolveChannel,
  required List<Attachment> attachments,
  required ToolStorage storage,
  required UiToolInvocationRequest request,
  required RunCancellation cancellation,
  required void Function(
    UiToolActionPhase phase, {
    String? summary,
    List<UiToolItemState>? items,
  })
  onProgress,
  required void Function(VoidCallback cancel) registerCancel,
  String workspaceDirectory = '',
  WorkspaceFileAccess? fileAccess,
}) async {
  registerCancel(cancellation.cancel);

  final args = Map<String, dynamic>.from(request.arguments);
  final tool = registry.byName(request.toolName);
  final summaryText = tool == null
      ? request.toolName
      : tool.describeAction(args);

  final executed = await executor.execute(
    ToolExecutionRequest(
      runId: runId,
      assistantMessageId: request.messageId,
      toolName: request.toolName,
      arguments: args,
      channel: resolveChannel(request.toolName, args),
      conversationId: request.conversationId,
      attachments: attachments,
      storage: storage,
      workspaceDirectory: workspaceDirectory,
      fileAccess: fileAccess,
      enabledTools: enabledTools,
      toolPolicies: toolPolicies,
      originUiTitle: request.uiTitle,
      forceSingleUseConfirmation: true,
    ),
    cancellation,
    onProgress: (update) {
      if (cancellation.isCancelled) return;
      final msg = update.trim();
      onProgress(
        UiToolActionPhase.running,
        summary: msg.isEmpty ? '执行中 · $summaryText' : msg,
      );
    },
  );

  return mapToolExecutionResultToUiResult(executed, summaryText: summaryText);
}

/// 将 [ToolExecutor] 的持久化结算结果映射为生成式 UI 状态条模型。
UiToolInvocationResult mapToolExecutionResultToUiResult(
  ToolExecutionResult executed, {
  required String summaryText,
}) {
  final record = executed.record;
  final message = record.result ?? executed.outcome?.content;
  switch (record.status) {
    case ToolCallStatus.succeeded:
      return UiToolInvocationResult(
        phase: UiToolActionPhase.succeeded,
        summary: '已完成 · $summaryText',
        resultText: message,
        toolCallId: record.id,
      );
    case ToolCallStatus.cancelled:
      return UiToolInvocationResult(
        phase: UiToolActionPhase.cancelled,
        summary: '已取消',
        toolCallId: record.id,
      );
    case ToolCallStatus.rejected:
      if (record.decision == ToolDecision.expired) {
        return UiToolInvocationResult(
          phase: UiToolActionPhase.timedOut,
          summary: '确认超时',
          toolCallId: record.id,
        );
      }
      if (record.decision == ToolDecision.rejected) {
        return UiToolInvocationResult(
          phase: UiToolActionPhase.rejected,
          summary: '已拒绝',
          toolCallId: record.id,
        );
      }
      return UiToolInvocationResult(
        phase: UiToolActionPhase.rejected,
        summary: '已拒绝',
        errorMessage: message,
        toolCallId: record.id,
      );
    case ToolCallStatus.failed:
    case ToolCallStatus.prepared:
    case ToolCallStatus.awaitingConfirmation:
    case ToolCallStatus.executing:
      return UiToolInvocationResult(
        phase: UiToolActionPhase.failed,
        summary: '执行失败',
        errorMessage: message,
        toolCallId: record.id,
      );
  }
}

/// 展示可随 [RunCancellation] 自动关闭的确认底板，防止切会话或取消后残留旧弹层。
Future<ToolConfirmationOutcome> _showCancellableConfirmationSheet({
  required BuildContext context,
  required ToolConfirmationRequest request,
  required String originUiTitle,
  required RunCancellation cancellation,
}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  BuildContext? sheetContext;
  var closed = false;

  void dismissIfOpen() {
    if (closed) return;
    final ctx = sheetContext;
    if (ctx != null && ctx.mounted) {
      Navigator.of(ctx).maybePop(ToolConfirmationOutcome.stopTask);
    }
  }

  unawaited(cancellation.whenCancelled.then((_) => dismissIfOpen()));

  final outcome = await showAppOptionSheet<ToolConfirmationOutcome>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      sheetContext = ctx;
      if (cancellation.isCancelled) {
        WidgetsBinding.instance.addPostFrameCallback((_) => dismissIfOpen());
      }
      return ToolConfirmationSheet(
        request: request,
        originUiTitle: originUiTitle,
      );
    },
  );
  closed = true;
  sheetContext = null;
  if (cancellation.isCancelled) return ToolConfirmationOutcome.stopTask;
  return outcome ?? ToolConfirmationOutcome.expired;
}
