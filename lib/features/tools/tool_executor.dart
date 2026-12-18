import '../workspace/workspace_file_access.dart';

import 'dart:async';
import 'dart:convert';

import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../core/error/failure.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import 'tool.dart';
import 'tool_permission_policy.dart';
import 'tool_permission_grants.dart';

/// 一次工具调用的执行请求。
class ToolExecutionRequest {
  const ToolExecutionRequest({
    required this.runId,
    required this.assistantMessageId,
    required this.toolName,
    required this.arguments,
    required this.channel,
    required this.conversationId,
    required this.attachments,
    required this.storage,
    this.workspaceDirectory = '',
    this.fileAccess,
    required this.enabledTools,
    required this.toolPolicies,
    this.providerCallId,
    this.originalArgumentsJson,
    this.providerData,
    this.target,
    this.recordId,
    this.originUiTitle,
    this.forceSingleUseConfirmation = false,
    this.remainingContextBudgetBytes,
    this.isRemoteSshWorkspace = false,
  });

  final String runId;
  final String assistantMessageId;
  final String toolName;
  final Map<String, dynamic> arguments;
  final ExecutionChannel channel;
  final String conversationId;
  final List<Attachment> attachments;
  final ToolStorage storage;
  final String workspaceDirectory;
  final WorkspaceFileAccess? fileAccess;

  /// 本次运行开放的工具范围与工具级策略（来自助手与该次运行配置）。
  final Set<String> enabledTools;
  final Map<String, ToolPolicy> toolPolicies;

  /// 模型协议自己的调用 id，用于结果回填。
  final String? providerCallId;
  final String? originalArgumentsJson;

  /// 需要随结果回传给模型的协议状态。
  final Map<String, dynamic>? providerData;
  final String? target;
  final String? recordId;

  /// 若由生成式 UI 界面内动作触发，记录来源界面标题供确认底板展示。
  final String? originUiTitle;

  /// 强制经由用户单次确认执行（不得被 fullAccess 自动放行，也不得复用或签发本轮授权）。
  final bool forceSingleUseConfirmation;

  /// 当前子轮剩余可用上下文预算（字节）；供工具目录按预算裁剪超大 Schema。
  final int? remainingContextBudgetBytes;

  /// 当前工作区是否为远程 SSH 环境（用于将 `shell` 取消标记为外部结果不明）。
  final bool isRemoteSshWorkspace;
}

/// 等待用户确认的请求：界面据此展示确认面板。
class ToolConfirmationRequest {
  const ToolConfirmationRequest({
    required this.record,
    required this.summary,
    required this.policy,
    this.expiresAt,
    this.applicationOperationsForRun = false,
    this.permission,
    this.originUiTitle,
    this.forceSingleUse = false,
  });

  final ToolCallRecord record;

  /// 一句话动作摘要（工具自己给出）。
  final String summary;

  /// 本次调用的策略（ask 才会走到确认）。
  final ToolPolicy policy;

  /// 批准后允许本轮后续应用操作；不扩大系统授权或运行工具范围。
  final bool applicationOperationsForRun;
  final ToolPermissionDecision? permission;

  /// 期限；为 null 时表示不限时，直到用户操作或取消任务；有值时到点按过期处理。
  final DateTime? expiresAt;

  /// 若由生成式 UI 触发，供确认面板展示「来自『X』界面」。
  final String? originUiTitle;

  /// 强制锁定仅本次授权，禁止切换为本轮授权。
  final bool forceSingleUse;
}

/// 执行结束后的结果：记录与工具返回内容。
class ToolExecutionResult {
  const ToolExecutionResult({required this.record, required this.outcome});

  final ToolCallRecord record;
  final ToolOutcome? outcome;

  bool get rejected => record.status == ToolCallStatus.rejected;

  /// 等待确认期间被用户停止。
  bool get cancelled => record.status == ToolCallStatus.cancelled;
}

/// 工具执行器：参数校验、策略决定、确认、执行与状态记录。
///
/// 只在这里决定「是否执行」与记录「执行结果」，Loop 只等待结果。
class ToolExecutor {
  ToolExecutor({
    required this.registry,
    required this.toolCalls,
    this.runs,
    this.onConfirmationRequired,
    this.onConfirmationRelaxed,
    this.prepareChannel,
    this.currentPolicy,
    this.currentMode,
    this.permissionMode = PermissionMode.basic,
    this.permissionRules = const [],
    this.currentRules,
    this.onExecuting,
    this.confirmationTimeout = ToolCallRepository.confirmationTimeout,
  });

  /// 动态来源的最新撤权检查；只能收紧固定快照。传入调用参数以支持 `mcp_call` 等代理工具复核底层目标。
  final Future<ToolPolicy> Function(Tool tool, Map<String, dynamic> arguments)?
  currentPolicy;

  /// 动态会话权限模式读取器（可选）；用于确认后复检期间感知模式收紧。
  final FutureOr<PermissionMode> Function()? currentMode;
  PermissionMode permissionMode;
  final List<ToolPermissionRule> permissionRules;
  final List<ToolPermissionRule> Function()? currentRules;
  ToolRegistry registry;
  final ToolCallRepository toolCalls;

  /// 运行中途热刷新扩展工具后更新执行器视图。
  void updateRegistry(ToolRegistry next) {
    registry = next;
  }

  final void Function(
    Tool tool,
    Map<String, dynamic> arguments,
    String toolCallId,
  )?
  onExecuting;

  /// 运行仓储：确认有结果后把运行从等待确认恢复为运行中，与执行进度一致。
  final AgentRunRepository? runs;

  /// 界面注册的确认入口；没有界面时按超时拒绝处理。
  Future<ToolDecision> Function(ToolConfirmationRequest request)?
  onConfirmationRequired;

  /// 运行中途切到放行后，通知展示层自动通过仍处于等待确认的调用。
  final void Function(String runId, String toolCallId)? onConfirmationRelaxed;

  final Duration confirmationTimeout;

  final _permissionGrants = ToolPermissionGrants();
  final List<_PendingConfirmation> _pendingConfirmations = [];

  void revokeGrants() => _permissionGrants.clear();

  /// 立即更新内存中的当前模式，保证下一毫秒内新派发的工具按新模式判定。
  void updatePermissionModeSync(PermissionMode mode) {
    permissionMode = mode;
  }

  /// 运行中途切换模式；切到放行时会按最新规则复检当前等待确认的调用，
  /// 仅对不再需要确认的调用自动放行，显式 ask / deny 规则保持不变。
  Future<void> setPermissionMode(PermissionMode mode) async {
    permissionMode = mode;
    await relaxPendingConfirmations();
  }

  Future<void> relaxPendingConfirmations() async {
    if (permissionMode != PermissionMode.fullAccess ||
        _pendingConfirmations.isEmpty) {
      return;
    }
    for (final pending in List<_PendingConfirmation>.of(
      _pendingConfirmations,
    )) {
      if (pending.forceSingleUseConfirmation ||
          pending.cancellation.isCancelled ||
          pending.relaxed.isCompleted) {
        continue;
      }
      final ToolPermissionDecision latest;
      try {
        (latest, _) = await _permissionFor(
          pending.tool,
          pending.record.arguments,
          pending.snapshotPolicy,
        );
      } on Failure {
        continue;
      }
      if (permissionMode != PermissionMode.fullAccess ||
          pending.cancellation.isCancelled ||
          pending.relaxed.isCompleted ||
          !_pendingConfirmations.contains(pending)) {
        continue;
      }
      if (latest.policy == ToolPolicy.allow) {
        onConfirmationRelaxed?.call(pending.record.runId, pending.record.id);
        if (!pending.relaxed.isCompleted) {
          pending.relaxed.complete(ToolDecision.approved);
        }
      }
    }
  }

  /// 策略和参数有效后才准备平台宿主；禁止的调用不触发服务或权限交互。
  final Future<void> Function(Tool tool, Map<String, dynamic> arguments)?
  prepareChannel;

  /// 执行一次工具调用；返回最终记录状态与工具输出。
  Future<ToolExecutionResult> execute(
    ToolExecutionRequest request,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    _permissionGrants.bind(request.runId, cancellation);
    final existing = request.recordId == null
        ? null
        : await toolCalls.getById(request.recordId!);
    if (existing != null &&
        (existing.runId != request.runId ||
            existing.assistantMessageId != request.assistantMessageId ||
            existing.toolName != request.toolName)) {
      throw const OperationFailure('工具调用与运行记录不一致');
    }
    if (existing != null &&
        existing.status != ToolCallStatus.prepared &&
        existing.status != ToolCallStatus.awaitingConfirmation) {
      return ToolExecutionResult(record: existing, outcome: null);
    }
    final tool = registry.byName(request.toolName);
    final arguments = freezeJson(existing?.arguments ?? request.arguments);
    if (tool == null) {
      // 未注册的工具名不会被"就近执行"。
      return _rejected(
        request,
        reason: '工具「${request.toolName}」不存在或未开放',
        errorCode: 'unknownTool',
        policy: ToolPolicy.deny,
      );
    }

    if (existing?.source case final source?) {
      if (source.kind != tool.source.kind ||
          source.id != tool.source.id ||
          source.originalName != tool.source.originalName ||
          source.definitionRevision != tool.source.definitionRevision) {
        return _rejected(
          request,
          reason: '工具定义与已记录调用不一致，本次调用未派发',
          errorCode: 'definitionChanged',
          policy: ToolPolicy.deny,
        );
      }
    }

    final snapshotPolicy = registry.policyFor(
      tool,
      request.enabledTools,
      request.toolPolicies,
    );
    late ToolPermissionDecision rawPermission;
    late String rulesRevision;
    try {
      (rawPermission, rulesRevision) = await _permissionFor(
        tool,
        arguments,
        snapshotPolicy,
      );
    } on StorageFailure {
      rethrow;
    } on Failure catch (failure) {
      return _rejected(
        request,
        reason: failure.userMessage,
        errorCode: failure is McpFailure ? failure.code : 'policyUnavailable',
        policy: ToolPolicy.deny,
      );
    }
    if (rawPermission.policy == ToolPolicy.deny) {
      return _rejected(
        request,
        reason: rawPermission.reason,
        errorCode: 'policyDenied',
        policy: rawPermission.policy,
        permission: rawPermission,
      );
    }
    var permission =
        request.forceSingleUseConfirmation &&
            rawPermission.policy == ToolPolicy.allow
        ? ToolPermissionDecision(
            policy: ToolPolicy.ask,
            request: rawPermission.request,
            reason: '来自界面动作，需本次确认',
            ruleKey: rawPermission.ruleKey,
          )
        : rawPermission;

    // 参数校验在派发前完成：缺参数属于模型响应问题，不进确认与执行。
    final validation = _validate(tool, arguments);
    if (validation != null) {
      final record = await _create(
        request,
        tool,
        status: ToolCallStatus.failed,
      );
      await toolCalls.markFailed(
        record.id,
        result: validation,
        errorCode: 'invalidArguments',
      );
      return ToolExecutionResult(
        record: await toolCalls.getById(record.id),
        outcome: ToolOutcome.failure(validation, errorCode: 'invalidArguments'),
      );
    }

    final record = await _create(
      request,
      tool,
      status: ToolCallStatus.prepared,
      arguments: arguments,
      permission: permission,
    );
    if (existing != null) {
      await toolCalls.recordPermission(record.id, permission);
    }
    if (cancellation.isCancelled) {
      return ToolExecutionResult(
        record: await toolCalls.markCancelled(record.id),
        outcome: null,
      );
    }
    try {
      await prepareChannel?.call(tool, arguments);
    } on StorageFailure {
      rethrow;
    } on Failure catch (failure) {
      final outcome = _failureOutcome(failure);
      final failed = await toolCalls.markFailed(
        record.id,
        result: failure.userMessage,
        errorCode: failure is ExecutionFailure
            ? failure.code.name
            : 'channelUnavailable',
      );
      return ToolExecutionResult(record: failed, outcome: outcome);
    }
    if (cancellation.isCancelled) {
      return ToolExecutionResult(
        record: await toolCalls.markCancelled(record.id),
        outcome: null,
      );
    }
    if (!request.forceSingleUseConfirmation &&
        permission.policy == ToolPolicy.ask &&
        permissionMode == PermissionMode.fullAccess) {
      // 准备通道期间用户可能已切到放行：重检避免弹出无意义的确认卡片。
      try {
        final (rechecked, recheckedRevision) = await _permissionFor(
          tool,
          arguments,
          snapshotPolicy,
        );
        if (rechecked.policy == ToolPolicy.allow) {
          permission = rechecked;
          rawPermission = rechecked;
          rulesRevision = recheckedRevision;
        }
      } on StorageFailure {
        rethrow;
      } on Failure {
        // 后续派发前复检会统一按最新策略处理。
      }
    }
    PermissionGrant? grant =
        !request.forceSingleUseConfirmation &&
            permission.policy == ToolPolicy.ask
        ? _permissionGrants.find(
            record: record,
            tool: tool,
            decision: permission,
            rulesRevision: rulesRevision,
          )
        : null;
    if (permission.policy == ToolPolicy.ask && grant == null) {
      final decision = await _confirm(
        record,
        tool,
        cancellation,
        permission: permission,
        snapshotPolicy: snapshotPolicy,
        originUiTitle: request.originUiTitle,
        forceSingleUseConfirmation: request.forceSingleUseConfirmation,
      );
      if (decision == null) {
        // 等待确认期间用户停止：结束等待，本次确认不再生效。
        return ToolExecutionResult(
          record: await toolCalls.markCancelled(record.id),
          outcome: null,
        );
      }
      // 决定已落库：批准与拒绝都让运行回到运行中（拒绝在返回结果前），
      // 界面上的运行状态与循环的实际进度保持一致。
      await runs?.resume(request.runId);
      if (!decision.isApproved) {
        return ToolExecutionResult(
          record: await toolCalls.getById(record.id),
          outcome: ToolOutcome.failure('用户拒绝了本次动作', errorCode: 'userRejected'),
        );
      }
      if (decision == ToolDecision.approvedForRun &&
          (request.forceSingleUseConfirmation ||
              !permission.canApproveForRun)) {
        return _rejectRecord(
          record.id,
          reason: '此操作不支持本轮授权',
          errorCode: 'invalidGrantScope',
        );
      }
      grant = _permissionGrants.issue(
        record: record,
        tool: tool,
        decision: permission,
        scope:
            !request.forceSingleUseConfirmation &&
                decision == ToolDecision.approvedForRun
            ? PermissionGrantScope.run
            : PermissionGrantScope.once,
        rulesRevision: rulesRevision,
        registry: registry,
        enabledTools: request.enabledTools,
      );
    }

    if (cancellation.isCancelled) {
      return ToolExecutionResult(
        record: await toolCalls.markCancelled(record.id),
        outcome: null,
      );
    }

    try {
      final (latest, revision) = await _permissionFor(
        tool,
        arguments,
        snapshotPolicy,
      );
      final tightened =
          latest.policy.index > rawPermission.policy.index ||
          (request.forceSingleUseConfirmation && revision != rulesRevision);
      if (latest.policy == ToolPolicy.deny ||
          tightened ||
          (latest.policy == ToolPolicy.ask &&
              (grant == null ||
                  !_permissionGrants.covers(
                    grant,
                    record: record,
                    tool: tool,
                    decision: latest,
                    rulesRevision: revision,
                  )))) {
        return await _rejectRecord(
          record.id,
          reason: '工具权限已收紧，本次调用未派发',
          errorCode: 'policyChanged',
          permission: latest,
        );
      }
      permission = latest;
    } on StorageFailure {
      rethrow;
    } on Failure catch (failure) {
      return await _rejectRecord(
        record.id,
        reason: failure.userMessage,
        errorCode: failure is McpFailure ? failure.code : 'policyUnavailable',
      );
    }

    if (cancellation.isCancelled) {
      return ToolExecutionResult(
        record: await toolCalls.markCancelled(record.id),
        outcome: null,
      );
    }

    // 先记录 executing 再派发：外部动作可能已经开始。
    await toolCalls.recordPermission(
      record.id,
      grant == null ||
              (!request.forceSingleUseConfirmation &&
                  permission.policy == ToolPolicy.allow)
          ? permission
          : permission.withGrant(grant),
    );
    await toolCalls.markExecuting(record.id);

    var externalActionDispatched = false;
    final context = ToolContext(
      conversationId: request.conversationId,
      runId: request.runId,
      toolCallId: record.id,
      storage: request.storage,
      attachments: request.attachments,
      workspaceDirectory: request.workspaceDirectory,
      fileAccess: request.fileAccess,
      confirmed: grant != null,
      permissionGrant: grant,
      remainingContextBudgetBytes: request.remainingContextBudgetBytes,
      markExternalActionDispatched: () => externalActionDispatched = true,
      checkPermission: () async {
        cancellation.throwIfCancelled();
        final (latest, revision) = await _permissionFor(
          tool,
          arguments,
          snapshotPolicy,
        );
        final tightened =
            latest.policy.index > rawPermission.policy.index ||
            (request.forceSingleUseConfirmation && revision != rulesRevision);
        if (latest.policy == ToolPolicy.deny ||
            tightened ||
            (latest.policy == ToolPolicy.ask &&
                (grant == null ||
                    !_permissionGrants.covers(
                      grant,
                      record: record,
                      tool: tool,
                      decision: latest,
                      rulesRevision: revision,
                    )))) {
          throw const OperationFailure('工具权限已收紧，本次操作未派发');
        }
      },
    );

    ToolOutcome outcome;
    var acceptingProgress = true;
    try {
      try {
        cancellation.throwIfCancelled();
        onExecuting?.call(tool, arguments, record.id);
        cancellation.throwIfCancelled();
        await context.checkPermission?.call();
        if (!tool.reportsExternalDispatch) {
          externalActionDispatched = true;
        }
        outcome = await tool.execute(
          arguments,
          context,
          cancellation,
          onProgress: onProgress == null
              ? null
              : (message) {
                  if (acceptingProgress && !cancellation.isCancelled) {
                    onProgress(message);
                  }
                },
        );
      } finally {
        acceptingProgress = false;
      }
    } on ToolCancelled {
      outcome = const ToolOutcome.cancelled('操作已取消');
    } on CancelledFailure {
      outcome = const ToolOutcome.cancelled('操作已取消');
    } on StorageFailure {
      await _markStorageFailure(record.id);
      rethrow;
    } on Failure catch (failure) {
      outcome = _failureOutcome(failure);
    } on ToolArgumentException catch (error) {
      outcome = ToolOutcome.failure(
        error.message,
        errorCode: 'invalidArguments',
      );
    } catch (error, stackTrace) {
      AppLogger.error('工具执行异常：${error.runtimeType}', null, stackTrace);
      outcome = const ToolOutcome.failure(
        '没有收到这次操作的完整结果。',
        errorCode: 'executionFailed',
      );
    }

    final uncertainCancelled =
        outcome.cancelled &&
        externalActionDispatched &&
        ToolCallRecord.isIrreversibleExternalTool(
          tool.name,
          arguments,
          source: tool.source,
          isRemoteSshWorkspace: request.isRemoteSshWorkspace,
        );

    final uncertainCancelText = _formatUncertainCancelledResult(
      outcome.content,
    );

    final ToolCallRecord updated;
    try {
      updated = switch (outcome) {
        ToolOutcome(cancelled: true) => await toolCalls.markCancelled(
          record.id,
          result: uncertainCancelled ? uncertainCancelText : outcome.content,
          artifacts: outcome.artifacts,
          errorCode: uncertainCancelled ? 'cancelled_uncertain' : null,
        ),
        ToolOutcome(ok: true) => await toolCalls.markSucceeded(
          record.id,
          result: outcome.content,
          artifacts: outcome.artifacts,
        ),
        _ => await toolCalls.markFailed(
          record.id,
          result: outcome.content,
          errorCode: outcome.errorCode,
          artifacts: outcome.artifacts,
        ),
      };
    } on Failure {
      await _markStorageFailure(record.id, result: outcome.content);
      rethrow;
    }
    return ToolExecutionResult(record: updated, outcome: outcome);
  }

  static const _uncertainCancelNotice = '操作已发出但结果不明，未自动撤销；继续前须先查证状态。';

  /// 取消不可逆外部工具时，若原输出为 JSON 对象则结构化写入不确定性字段，
  /// 避免破坏调用方与展示层的 JSON 解析。
  static String _formatUncertainCancelledResult(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '操作已取消') {
      return _uncertainCancelNotice;
    }
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          return jsonEncode({
            ...decoded,
            'executionCertainty': 'uncertain',
            'uncertainOutcomeNote': _uncertainCancelNotice,
          });
        }
      } on FormatException {
        // 非合法 JSON 时回落到文本拼接。
      }
    }
    return '$raw；$_uncertainCancelNotice';
  }

  Future<PermissionMode> _resolvePermissionMode() async {
    final live = currentMode;
    if (live == null) return permissionMode;
    return await live();
  }

  Future<(ToolPermissionDecision, String)> _permissionFor(
    Tool tool,
    Map<String, dynamic> arguments,
    ToolPolicy snapshotPolicy,
  ) async {
    var latestRules = currentRules?.call() ?? permissionRules;
    var mode = await _resolvePermissionMode();
    var decision = evaluateToolPermission(
      mode: mode,
      tool: tool,
      arguments: arguments,
      snapshotPolicy: snapshotPolicy,
      rules: permissionRules,
    );
    final latest = evaluateToolPermission(
      mode: mode,
      tool: tool,
      arguments: arguments,
      snapshotPolicy: snapshotPolicy,
      rules: latestRules,
    );
    if (latest.policy.index > decision.policy.index ||
        (latest.policy == decision.policy &&
            latest.ruleKey != null &&
            decision.ruleKey == null)) {
      decision = latest;
    }
    if (decision.policy != ToolPolicy.deny) {
      final livePolicy = await currentPolicy?.call(tool, arguments);
      // 来源检查可能等待数据库或连接状态；规则和当前模式读取放在这些异步等待之后。
      latestRules = currentRules?.call() ?? permissionRules;
      mode = await _resolvePermissionMode();
      final refreshed = evaluateToolPermission(
        mode: mode,
        tool: tool,
        arguments: arguments,
        snapshotPolicy: snapshotPolicy,
        rules: latestRules,
      );
      final refreshedSnapshot = evaluateToolPermission(
        mode: mode,
        tool: tool,
        arguments: arguments,
        snapshotPolicy: snapshotPolicy,
        rules: permissionRules,
      );
      decision =
          refreshed.policy.index > refreshedSnapshot.policy.index ||
              (refreshed.policy == refreshedSnapshot.policy &&
                  refreshed.ruleKey != null &&
                  refreshedSnapshot.ruleKey == null)
          ? refreshed
          : refreshedSnapshot;
      if (livePolicy != null && livePolicy.index > decision.policy.index) {
        decision = ToolPermissionDecision(
          policy: livePolicy,
          request: decision.request,
          reason: '工具来源的授权已收紧',
          ruleKey: 'sourcePolicy',
        );
      }
    }
    List<Map<String, dynamic>> documents(List<ToolPermissionRule> rules) =>
        (rules.toList()..sort((a, b) => a.key.compareTo(b.key)))
            .map((rule) => rule.toJson())
            .toList();
    return (
      decision,
      definitionDigest([documents(permissionRules), documents(latestRules)]),
    );
  }

  Future<ToolExecutionResult> _rejectRecord(
    String id, {
    required String reason,
    required String errorCode,
    ToolPermissionDecision? permission,
  }) async => ToolExecutionResult(
    record: await toolCalls.markRejected(
      id,
      result: reason,
      errorCode: errorCode,
      permission: permission,
    ),
    outcome: ToolOutcome.failure(reason, errorCode: errorCode),
  );

  ToolOutcome _failureOutcome(Failure failure) => ToolOutcome.failure(
    failure.userMessage,
    errorCode: failure is ExecutionFailure
        ? failure.code.name
        : 'executionFailed',
  );

  Future<void> _markStorageFailure(String id, {String? result}) async {
    try {
      await toolCalls.markFailed(
        id,
        errorCode: 'storageError',
        result: result ?? '相月未能保存这次对话，任务已停止。',
      );
    } on Failure {
      // 原异常由调用者收口；数据库仍不可写时由启动核对处理 executing。
      AppLogger.error('工具结果未能持久化，需在启动时核对');
    }
  }

  /// 命令执行类工具确认不设限时，避免审阅命令时被自动超时拒绝。
  static bool _hasConfirmationTimeout(
    ToolCallRecord record,
    ToolPermissionDecision permission,
  ) =>
      !permission.request.effects.contains(ToolEffect.codeExecution) &&
      record.toolName != 'shell' &&
      record.toolName != 'android_shell' &&
      record.toolName != 'root_device' &&
      record.toolName != 'install_packages';

  /// 请求确认并等待决定；无界面按拒绝，停止按取消，限时工具到点按过期。
  ///
  /// 返回 null 表示等待期间被停止。
  Future<ToolDecision?> _confirm(
    ToolCallRecord record,
    Tool tool,
    RunCancellation cancellation, {
    required ToolPermissionDecision permission,
    required ToolPolicy snapshotPolicy,
    String? originUiTitle,
    bool forceSingleUseConfirmation = false,
  }) async {
    final hasTimeout =
        forceSingleUseConfirmation ||
        _hasConfirmationTimeout(record, permission);
    final awaiting = await toolCalls.requestConfirmation(
      record.id,
      hasTimeout: hasTimeout,
    );
    final expiresAt = hasTimeout
        ? (awaiting.confirmationExpiresAt ??
              DateTime.now().add(confirmationTimeout))
        : null;

    if (expiresAt != null && !expiresAt.isAfter(DateTime.now())) {
      await toolCalls.recordDecision(record.id, ToolDecision.expired);
      return ToolDecision.expired;
    }

    if (!forceSingleUseConfirmation &&
        permissionMode == PermissionMode.fullAccess) {
      final (latest, _) = await _permissionFor(
        tool,
        record.arguments,
        snapshotPolicy,
      );
      if (latest.policy == ToolPolicy.allow) {
        final saved = await toolCalls.recordDecision(
          record.id,
          ToolDecision.approved,
        );
        return saved.decision;
      }
    }

    final callback = onConfirmationRequired;
    if (callback == null && expiresAt == null) {
      await toolCalls.recordDecision(record.id, ToolDecision.rejected);
      return ToolDecision.rejected;
    }

    Completer<ToolDecision>? expired;
    Timer? timer;
    if (expiresAt != null) {
      expired = Completer<ToolDecision>();
      timer = Timer(
        expiresAt.difference(DateTime.now()),
        () => expired!.complete(ToolDecision.expired),
      );
    }
    final pending = _PendingConfirmation(
      record: awaiting,
      tool: tool,
      snapshotPolicy: snapshotPolicy,
      cancellation: cancellation,
      forceSingleUseConfirmation: forceSingleUseConfirmation,
    );
    _pendingConfirmations.add(pending);
    try {
      final decision = await Future.any([
        if (callback != null)
          callback(
            ToolConfirmationRequest(
              record: awaiting,
              summary: tool.describeAction(record.arguments),
              policy: ToolPolicy.ask,
              expiresAt: expiresAt,
              applicationOperationsForRun:
                  !forceSingleUseConfirmation && permission.canApproveForRun,
              permission: permission,
              originUiTitle: originUiTitle,
              forceSingleUse: forceSingleUseConfirmation,
            ),
          ),
        if (expired != null) expired.future,
        pending.relaxed.future,
        cancellation.whenCancelled.then((_) => ToolDecision.expired),
      ]);
      if (cancellation.isCancelled) return null;
      final saved = await toolCalls.recordDecision(record.id, decision);
      return saved.decision;
    } finally {
      _pendingConfirmations.remove(pending);
      timer?.cancel();
    }
  }

  /// 参数校验：必填与声明类型由工具的 schema 决定。
  String? _validate(Tool tool, Map<String, dynamic> arguments) {
    // 远程工具可使用组合/$ref 等完整 JSON Schema，由服务端验证。
    // 内置工具的有限 schema 校验不能误拒绝合法的远程参数。
    if (tool.source.kind == ToolSourceKind.mcp) {
      return tool.validateArguments(arguments);
    }
    final schema = tool.inputSchema;
    final required = schema['required'];
    if (required is List) {
      for (final key in required) {
        if (key is! String) continue;
        final value = arguments[key];
        final property = (schema['properties'] as Map?)?[key];
        final allowsEmpty = property is Map && property['minLength'] == 0;
        if (value == null ||
            (value is String && value.trim().isEmpty && !allowsEmpty)) {
          return '缺少必填参数「$key」';
        }
      }
    }
    final properties = schema['properties'];
    if (properties is Map) {
      for (final entry in arguments.entries) {
        final property = properties[entry.key];
        if (property is! Map) {
          return '参数「${entry.key}」不在工具定义里';
        }
        final expected = property['type'];
        if (expected is! String) continue;
        final value = entry.value;
        final matches = switch (expected) {
          'string' => value is String,
          'integer' => value is int || value is num,
          'number' => value is num || value is String,
          'boolean' => value is bool || value is String,
          'object' => value is Map,
          'array' => value is List,
          _ => true,
        };
        if (!matches) {
          return '参数「${entry.key}」类型应为 $expected';
        }
      }
    }
    return tool.validateArguments(arguments);
  }

  Future<ToolCallRecord> _create(
    ToolExecutionRequest request,
    Tool tool, {
    required ToolCallStatus status,
    Map<String, dynamic>? arguments,
    ToolPermissionDecision? permission,
  }) {
    if (request.recordId != null) return toolCalls.getById(request.recordId!);
    return toolCalls.create(
      ToolCallRecord(
        id: generateId(),
        runId: request.runId,
        assistantMessageId: request.assistantMessageId,
        providerCallId: request.providerCallId,
        toolName: tool.name,
        source: tool.source,
        permission: permission,
        arguments: arguments ?? freezeJson(request.arguments),
        originalArgumentsJson: request.originalArgumentsJson,
        providerData: request.providerData,
        target: request.target ?? tool.describeAction(request.arguments),
        channel: request.channel,
        defaultPolicy: tool.defaultPolicy,
        status: status,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 未执行的调用也留下记录：拒绝与未开放都能在记录里查到。
  Future<ToolExecutionResult> _rejected(
    ToolExecutionRequest request, {
    required String reason,
    required String errorCode,
    required ToolPolicy policy,
    ToolPermissionDecision? permission,
  }) async {
    if (request.recordId case final id?) {
      return ToolExecutionResult(
        record: await toolCalls.markRejected(
          id,
          result: reason,
          errorCode: errorCode,
          permission: permission,
        ),
        outcome: ToolOutcome.failure(reason, errorCode: errorCode),
      );
    }
    final record = await toolCalls.create(
      ToolCallRecord(
        id: generateId(),
        runId: request.runId,
        assistantMessageId: request.assistantMessageId,
        providerCallId: request.providerCallId,
        toolName: request.toolName,
        source: registry.byName(request.toolName)?.source,
        permission: permission,
        arguments: freezeJson(request.arguments),
        target: request.target,
        channel: request.channel,
        defaultPolicy: policy,
        status: ToolCallStatus.rejected,
        result: reason,
        errorCode: errorCode,
        createdAt: DateTime.now(),
        finishedAt: DateTime.now(),
      ),
    );
    return ToolExecutionResult(
      record: record,
      outcome: ToolOutcome.failure(reason, errorCode: errorCode),
    );
  }
}

class _PendingConfirmation {
  _PendingConfirmation({
    required this.record,
    required this.tool,
    required this.snapshotPolicy,
    required this.cancellation,
    this.forceSingleUseConfirmation = false,
  });

  final ToolCallRecord record;
  final Tool tool;
  final ToolPolicy snapshotPolicy;
  final RunCancellation cancellation;
  final bool forceSingleUseConfirmation;
  final relaxed = Completer<ToolDecision>();
}
