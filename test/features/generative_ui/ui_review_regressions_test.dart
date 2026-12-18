import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/features/chat/active_conversation.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/generative_ui/engine/ui_parser.dart';
import 'package:phase/features/generative_ui/engine/ui_tool_data_resolver.dart';
import 'package:phase/features/generative_ui/engine/ui_validator.dart';
import 'package:phase/features/generative_ui/models/ui_action.dart';
import 'package:phase/features/generative_ui/models/ui_document.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';
import 'package:phase/features/generative_ui/state/branch_tool_calls_tracker.dart';
import 'package:phase/features/generative_ui/state/ui_block_controller.dart';
import 'package:phase/features/generative_ui/state/ui_tool_action_runner.dart';
import 'package:phase/features/generative_ui/widgets/ui_block_host.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_permission_policy.dart';
import 'package:phase/features/tools/tool_registry.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../tools/tool_loop_harness.dart';

Widget _harness(Widget child) => MaterialApp(
  theme: AppTheme.light(),
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(size: const Size(390, 844), disableAnimations: true),
    child: inner!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 390,
        child: ListView(padding: const EdgeInsets.all(12), children: [child]),
      ),
    ),
  ),
);

UiDocument _parseDoc(String xml) =>
    UiValidator().validate(UiParser.parseDocument(xml));

class _UnusedStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  String artifactsDirectory(String conversationId) => '/unused';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw StateError('Unused storage');

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw StateError('Unused storage');
}

void main() {
  group('PR #44 P1-1：UI 工具调用经由 ToolExecutor（范围、deny、校验、单次确认、撤权、持久化）', () {
    late ToolLoopHarness harness;
    late FakeChannelDriver driver;
    late ToolRegistry registry;
    late String conversationId;
    final fetched = <HttpFetchRequest>[];
    final confirmations = <ToolConfirmationRequest>[];
    List<ToolPermissionRule> liveRules = [];
    PermissionMode liveMode = PermissionMode.basic;
    ToolPolicy liveSourcePolicy = ToolPolicy.allow;
    Future<ToolDecision> Function(ToolConfirmationRequest)? decide;

    setUp(() async {
      fetched.clear();
      confirmations.clear();
      liveRules = [];
      liveMode = PermissionMode.basic;
      liveSourcePolicy = ToolPolicy.allow;
      decide = null;

      driver = FakeChannelDriver();
      registry = buildBuiltInRegistry(
        platform: () => driver,
        httpFetch: (request) async {
          fetched.add(request);
          return HttpFetchResult(
            statusCode: 200,
            body: utf8.encode('ok:${request.uri}'),
            truncated: false,
          );
        },
      );
      harness = await ToolLoopHarness.create(registry: registry);
      final conv = await (await harness.conversations()).createConversation();
      conversationId = conv.id;
      await (await harness.runs()).create(
        AgentRun(
          id: 'ui-run-1',
          conversationId: conversationId,
          inputMessageId: 'msg-ui-1',
          createdAt: DateTime.now(),
          configuration: const RunConfiguration(
            connection: RunConnection(
              profileId: 'generative_ui',
              protocol: 'openaiResponses',
              baseUrl: '',
              requiresKey: false,
            ),
            modelSelection: ModelSelection(
              profileId: 'generative_ui',
              modelId: 'generative_ui',
            ),
            systemPrompt: '',
          ),
        ),
      );
    });

    tearDown(() => driver.dispose());

    Future<ToolExecutor> buildExecutor({
      PermissionMode mode = PermissionMode.basic,
      List<ToolPermissionRule> rules = const [],
    }) async {
      liveMode = mode;
      return ToolExecutor(
        registry: registry,
        toolCalls: await harness.toolCalls(),
        permissionMode: mode,
        currentMode: () => liveMode,
        permissionRules: rules,
        currentRules: () => liveRules,
        currentPolicy: (_, _) async => liveSourcePolicy,
        onConfirmationRequired: (req) async {
          confirmations.add(req);
          return decide == null ? ToolDecision.approved : await decide!(req);
        },
      );
    }

    UiToolInvocationRequest makeRequest({
      String toolName = 'http_request',
      Map<String, Object?> arguments = const {'url': 'https://example.com/api'},
      String uiTitle = '诊断面板',
    }) => UiToolInvocationRequest(
      conversationId: conversationId,
      branchScopeKey: '',
      messageId: 'msg-ui-1',
      blockId: 'blk-ui-1',
      uiId: 'diag',
      uiTitle: uiTitle,
      revision: 1,
      actionId: 'act-1',
      attempt: 1,
      idempotencyKey: 'idem-1',
      toolName: toolName,
      arguments: arguments,
    );

    test('未启用的工具被 ToolExecutor 拒绝且留存 rejected 记录，不触发确认也不执行工具', () async {
      final executor = await buildExecutor();
      final result = await runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: const {'list_apps'}, // 未启用 http_request
        toolPolicies: policiesForMode(PermissionMode.basic, registry.tools),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );

      expect(result.phase, UiToolActionPhase.rejected);
      expect(confirmations, isEmpty);
      expect(fetched, isEmpty);
      expect(result.toolCallId, isNotNull);

      final persisted = await (await harness.toolCalls()).getById(
        result.toolCallId!,
      );
      expect(persisted.status, ToolCallStatus.rejected);
      expect(persisted.errorCode, 'policyDenied');
    });

    test('显式 deny 规则的工具即使在 fullAccess 模式下也直接拒绝，不执行工具', () async {
      final denyRule = const ToolPermissionRule(
        sourceKind: ToolSourceKind.builtIn,
        sourceId: 'builtIn',
        toolName: 'http_request',
        policy: ToolPolicy.deny,
      );
      liveRules = [denyRule];
      final executor = await buildExecutor(
        mode: PermissionMode.fullAccess,
        rules: [denyRule],
      );

      final result = await runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(
          PermissionMode.fullAccess,
          registry.tools,
        ),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );

      expect(result.phase, UiToolActionPhase.rejected);
      expect(confirmations, isEmpty);
      expect(fetched, isEmpty);
      final persisted = await (await harness.toolCalls()).getById(
        result.toolCallId!,
      );
      expect(persisted.status, ToolCallStatus.rejected);
      expect(persisted.errorCode, 'policyDenied');
    });

    test('非法参数经 ToolExecutor schema 校验直接失败并持久化 invalidArguments', () async {
      final executor = await buildExecutor();
      final result = await runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(PermissionMode.basic, registry.tools),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(arguments: const {}), // 缺少必填 url
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );

      expect(result.phase, UiToolActionPhase.failed);
      expect(confirmations, isEmpty);
      expect(fetched, isEmpty);
      final persisted = await (await harness.toolCalls()).getById(
        result.toolCallId!,
      );
      expect(persisted.status, ToolCallStatus.failed);
      expect(persisted.errorCode, 'invalidArguments');
    });

    test('fullAccess 与等待确认期间切换放行均不可绕过 UI 单次确认，且拒绝 approvedForRun', () async {
      final executor = await buildExecutor(mode: PermissionMode.fullAccess);
      final gate = Completer<ToolDecision>();
      decide = (req) async {
        // 等待确认期间调用 setPermissionMode(fullAccess) 不得自动放行 UI 确认
        await executor.setPermissionMode(PermissionMode.fullAccess);
        return gate.future;
      };

      final future = runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(
          PermissionMode.fullAccess,
          registry.tools,
        ),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(uiTitle: '接口调试'),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );

      await pumpEventQueue();
      expect(confirmations, hasLength(1));
      expect(confirmations.single.originUiTitle, '接口调试');
      expect(confirmations.single.forceSingleUse, isTrue);
      expect(confirmations.single.applicationOperationsForRun, isFalse);
      expect(fetched, isEmpty);

      // 若误传 approvedForRun，ToolExecutor 应明确拒绝
      gate.complete(ToolDecision.approvedForRun);
      final rejectedGrant = await future;
      expect(rejectedGrant.phase, UiToolActionPhase.rejected);
      expect(fetched, isEmpty);
      final persistedRejected = await (await harness.toolCalls()).getById(
        rejectedGrant.toolCallId!,
      );
      expect(persistedRejected.errorCode, 'invalidGrantScope');

      // 再次调用返回单次 approved 才允许执行，并落库 succeeded 与 once 授权
      decide = (_) async => ToolDecision.approved;
      final ok = await runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(
          PermissionMode.fullAccess,
          registry.tools,
        ),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(uiTitle: '接口调试'),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );
      expect(ok.phase, UiToolActionPhase.succeeded);
      expect(fetched, hasLength(1));
      final persistedOk = await (await harness.toolCalls()).getById(
        ok.toolCallId!,
      );
      expect(persistedOk.status, ToolCallStatus.succeeded);
      expect(persistedOk.permission?.grantScope, PermissionGrantScope.once);
    });

    test('确认期间权限收紧（新增 deny 规则或模式从 fullAccess 收紧为 basic）时拦截派发', () async {
      // 场景 A：确认期间新增显式 deny 规则
      final executorA = await buildExecutor(mode: PermissionMode.basic);
      decide = (_) async {
        liveRules = [
          const ToolPermissionRule(
            sourceKind: ToolSourceKind.builtIn,
            sourceId: 'builtIn',
            toolName: 'http_request',
            policy: ToolPolicy.deny,
          ),
        ];
        return ToolDecision.approved;
      };
      final resA = await runGenerativeUiToolCall(
        executor: executorA,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(PermissionMode.basic, registry.tools),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );
      expect(resA.phase, UiToolActionPhase.rejected);
      expect(fetched, isEmpty);
      final recA = await (await harness.toolCalls()).getById(resA.toolCallId!);
      expect(recA.errorCode, 'policyChanged');

      // 场景 B：fullAccess 确认期间模式收紧为 basic
      liveRules = [];
      final executorB = await buildExecutor(mode: PermissionMode.fullAccess);
      decide = (_) async {
        liveMode = PermissionMode.basic;
        return ToolDecision.approved;
      };
      final resB = await runGenerativeUiToolCall(
        executor: executorB,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(
          PermissionMode.fullAccess,
          registry.tools,
        ),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(),
        cancellation: RunCancellation(),
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );
      expect(resB.phase, UiToolActionPhase.rejected);
      expect(fetched, isEmpty);
      final recB = await (await harness.toolCalls()).getById(resB.toolCallId!);
      expect(recB.errorCode, 'policyChanged');
    });

    test('确认期间取消（如切走会话触发 cancellation）立即中止并落库 cancelled，不执行工具', () async {
      final executor = await buildExecutor();
      final cancellation = RunCancellation();
      final never = Completer<ToolDecision>();
      decide = (_) => never.future;

      final future = runGenerativeUiToolCall(
        executor: executor,
        registry: registry,
        enabledTools: registry.tools.map((t) => t.name).toSet(),
        toolPolicies: policiesForMode(PermissionMode.basic, registry.tools),
        runId: 'ui-run-1',
        resolveChannel: (_, _) => ExecutionChannel.app,
        attachments: const [],
        storage: _UnusedStorage(),
        request: makeRequest(),
        cancellation: cancellation,
        onProgress: (_, {summary, items}) {},
        registerCancel: (_) {},
      );

      await pumpEventQueue();
      expect(confirmations, hasLength(1));
      cancellation.cancel();

      final result = await future;
      expect(result.phase, UiToolActionPhase.cancelled);
      expect(fetched, isEmpty);
      final rec = await (await harness.toolCalls()).getById(result.toolCallId!);
      expect(rec.status, ToolCallStatus.cancelled);
    });

    testWidgets(
      'ToolConfirmationSheet 自动读取 ToolConfirmationRequest.originUiTitle 并锁定单次授权',
      (tester) async {
        final record = ToolCallRecord(
          id: 'tc-ui-confirm',
          runId: 'ui-run-1',
          assistantMessageId: 'msg-ui-1',
          toolName: 'open_app',
          arguments: const {'packageName': 'app.example'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: DateTime.now(),
        );

        await tester.pumpWidget(
          _harness(
            ToolConfirmationSheet(
              request: ToolConfirmationRequest(
                record: record,
                summary: '打开应用',
                policy: ToolPolicy.ask,
                applicationOperationsForRun: true,
                originUiTitle: '依赖安装',
                forceSingleUse: true,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('tool-confirmation-ui-origin-badge')),
          findsOneWidget,
        );
        expect(find.textContaining('来自「依赖安装」界面 · 仅本次授权'), findsOneWidget);
        expect(find.text('本轮均允许'), findsNothing);
      },
    );

    testWidgets('executeGenerativeUiToolAction 确认期间切换会话时自动关闭确认底板并取消，不执行工具', (
      tester,
    ) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 20));
      });

      // 先绑定初始活跃会话为 conversationId
      harness.container
          .read(activeConversationProvider.notifier)
          .open(conversationId);

      late BuildContext hostContext;
      late WidgetRef hostRef;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  hostContext = context;
                  hostRef = ref;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      UiToolInvocationResult? earlyResult;
      final resultFuture =
          executeGenerativeUiToolAction(
            context: hostContext,
            ref: hostRef,
            request: makeRequest(uiTitle: '切会话验证'),
            onProgress: (_, {summary, items}) {},
            registerCancel: (_) {},
          ).then((value) {
            earlyResult = value;
            return value;
          });

      await pumpUntil(
        tester,
        () =>
            earlyResult != null ||
            find
                .byKey(const ValueKey('tool-confirmation-ui-origin-badge'))
                .evaluate()
                .isNotEmpty,
        reason: '等待确认底板打开超时',
      );
      expect(
        find.byKey(const ValueKey('tool-confirmation-ui-origin-badge')),
        findsOneWidget,
        reason: earlyResult == null
            ? 'confirmation sheet never opened'
            : 'returned early: phase=${earlyResult!.phase} summary=${earlyResult!.summary} error=${earlyResult!.errorMessage}',
      );

      // 确认期间切走会话 -> 立即取消并自动关闭确认底板
      harness.container
          .read(activeConversationProvider.notifier)
          .open('other-conversation-id');
      await pumpUntil(
        tester,
        () =>
            earlyResult != null &&
            find
                .byKey(const ValueKey('tool-confirmation-ui-origin-badge'))
                .evaluate()
                .isEmpty,
        reason: '切走会话后确认底板未自动关闭并取消',
      );

      final result = await resultFuture;
      expect(result.phase, UiToolActionPhase.cancelled);
      expect(fetched, isEmpty);
      expect(
        find.byKey(const ValueKey('tool-confirmation-ui-origin-badge')),
        findsNothing,
      );
      expect(result.toolCallId, isNotNull);
      final persisted = await tester.runAsync(
        () async => (await harness.toolCalls()).getById(result.toolCallId!),
      );
      expect(persisted?.status, ToolCallStatus.cancelled);
    });
  });

  group('PR #44 P1-2：取消后立即重试的异步竞争与终态防覆盖', () {
    test('旧 attempt 迟到进度与 resolve/throw 不会清理新 attempt 的倒计时与取消句柄', () async {
      final doc = _parseDoc('''
<phase-ui version="1" id="race" form="card" title="异步竞争">
  <Button label="执行"/>
</phase-ui>''');
      final controller = UiBlockController(
        doc: doc,
        conversationId: 'c1',
        messageId: 'm1',
        branchScopeKey: '',
        blockId: 'blk-race',
      );
      addTearDown(controller.dispose);

      final attempt1Completer = Completer<UiToolInvocationResult>();
      late void Function(
        UiToolActionPhase phase, {
        String? summary,
        List<UiToolItemState>? items,
      })
      attempt1Progress;
      var cancel1Called = 0;

      final f1 = controller.triggerToolAction(
        actionId: 'install',
        toolName: 'shell',
        arguments: const {'command': 'echo 1'},
        executor: (req, {required onProgress, required registerCancel}) {
          attempt1Progress = onProgress;
          registerCancel(() => cancel1Called++);
          return attempt1Completer.future;
        },
      );

      // 1. 取消 attempt 1
      controller.cancelToolAction('install');
      expect(cancel1Called, 1);
      expect(
        controller.actionStateOf('install', 'shell').phase,
        UiToolActionPhase.cancelled,
      );

      // 1b. 同 attempt 1 取消后的迟到进度不得把 cancelled 覆盖回 running / awaitingConfirmation
      attempt1Progress(UiToolActionPhase.running, summary: '迟到进度');
      expect(
        controller.actionStateOf('install', 'shell').phase,
        UiToolActionPhase.cancelled,
      );

      // 2. 立即重试触发 attempt 2
      final attempt2Completer = Completer<UiToolInvocationResult>();
      var cancel2Called = 0;
      final f2 = controller.triggerToolAction(
        actionId: 'install',
        toolName: 'shell',
        arguments: const {'command': 'echo 1'},
        executor: (req, {required onProgress, required registerCancel}) {
          registerCancel(() => cancel2Called++);
          return attempt2Completer.future;
        },
      );

      expect(controller.actionStateOf('install', 'shell').attempt, 2);
      expect(
        controller.actionStateOf('install', 'shell').phase,
        UiToolActionPhase.awaitingConfirmation,
      );

      // 3. 让旧 attempt 1 迟到结算（并再发一次迟到进度）
      attempt1Progress(UiToolActionPhase.running, summary: '旧进度');
      attempt1Completer.complete(
        const UiToolInvocationResult(
          phase: UiToolActionPhase.succeeded,
          summary: '旧结果',
        ),
      );
      await f1;

      // 4. 验证 attempt 2 丝毫不受影响：仍为 awaitingConfirmation，且取消句柄仍指向 cancel2
      final afterOldSettle = controller.actionStateOf('install', 'shell');
      expect(afterOldSettle.attempt, 2);
      expect(afterOldSettle.phase, UiToolActionPhase.awaitingConfirmation);
      expect(afterOldSettle.confirmationLeftSeconds, isNotNull);

      // 5. 取消 attempt 2 必须仍能触发 cancel2（证明旧 attempt 收尾未清掉新 attempt 的取消句柄）
      controller.cancelToolAction('install');
      expect(cancel2Called, 1);
      expect(
        controller.actionStateOf('install', 'shell').phase,
        UiToolActionPhase.cancelled,
      );

      attempt2Completer.completeError(Exception('late boom'));
      await f2;
      expect(
        controller.actionStateOf('install', 'shell').phase,
        UiToolActionPhase.cancelled,
      );
    });

    test('取消后迟到的 registerCancel 会立即触发取消，不挂载到控制器', () async {
      final doc = _parseDoc('''
<phase-ui version="1" id="late-reg" form="card" title="迟到注册">
  <Button label="执行"/>
</phase-ui>''');
      final controller = UiBlockController(
        doc: doc,
        conversationId: 'c1',
        messageId: 'm1',
        branchScopeKey: '',
        blockId: 'blk-late-reg',
      );
      addTearDown(controller.dispose);

      final completer = Completer<UiToolInvocationResult>();
      late void Function(VoidCallback) capturedRegisterCancel;

      final f = controller.triggerToolAction(
        actionId: 'a1',
        toolName: 'shell',
        arguments: const {'command': 'ls'},
        executor: (req, {required onProgress, required registerCancel}) {
          capturedRegisterCancel = registerCancel;
          return completer.future;
        },
      );

      controller.cancelToolAction('a1');
      var lateCancelled = false;
      capturedRegisterCancel(() => lateCancelled = true);
      expect(lateCancelled, isTrue);

      completer.complete(
        const UiToolInvocationResult(
          phase: UiToolActionPhase.succeeded,
          summary: 'late',
        ),
      );
      await f;
      expect(
        controller.actionStateOf('a1', 'shell').phase,
        UiToolActionPhase.cancelled,
      );
    });
  });

  group('PR #44 P1-3：重启/重建恢复后重试保留原参数 + 敏感/不可恢复参数禁用重试', () {
    const toolXml = '''
<phase-ui version="1" id="retry-args" form="card" title="参数重试">
  <Button label="发起请求" action="tool_call" actionId="req1" tool="http_request" args='{"url":"https://example.com/v2","method":"POST"}'/>
</phase-ui>''';

    testWidgets('持久化后模拟重启恢复并重建 UiBlockHost，点重试仍准确传回原始参数', (tester) async {
      GeneratedUiStateRecord? persisted;
      final receivedRequests = <UiToolInvocationRequest>[];

      const part = GeneratedUiPart(
        partId: 'p-retry',
        blockId: 'blk-retry',
        uiId: 'retry-args',
        title: '参数重试',
        form: 'card',
        rawSource: toolXml,
        status: GeneratedUiStatus.ready,
      );

      final firstAttempt = Completer<UiToolInvocationResult>();
      await tester.pumpWidget(
        _harness(
          UiBlockHost(
            key: const ValueKey('host-session-1'),
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            onPersistState: (r) async => persisted = r,
            onExecuteToolAction:
                (req, {required onProgress, required registerCancel}) {
                  receivedRequests.add(req);
                  return firstAttempt.future;
                },
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('发起请求'));
      await tester.pump();

      expect(receivedRequests, hasLength(1));
      expect(receivedRequests.single.arguments, {
        'url': 'https://example.com/v2',
        'method': 'POST',
      });
      expect(persisted, isNotNull);

      // 模拟经 SQLite JSON 往返并重启恢复（in-flight -> incomplete）
      final serializedActions = {
        for (final e in persisted!.actionStates.entries)
          e.key: UiToolActionState.fromJson(e.value.toJson()),
      };
      final restoredRecord = persisted!.copyWith(
        actionStates: serializedActions,
      );

      // 销毁旧 UiBlockHost（内存状态全清）并以持久化记录重新挂载
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final retryRequests = <UiToolInvocationRequest>[];
      await tester.pumpWidget(
        _harness(
          UiBlockHost(
            key: const ValueKey('host-session-2'),
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            persistedRecord: restoredRecord,
            onExecuteToolAction:
                (req, {required onProgress, required registerCancel}) async {
                  retryRequests.add(req);
                  return const UiToolInvocationResult(
                    phase: UiToolActionPhase.succeeded,
                    summary: '重试成功',
                  );
                },
          ),
        ),
      );
      await tester.pump();

      expect(find.text('上次执行未完成'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(retryRequests, hasLength(1));
      expect(retryRequests.single.arguments, {
        'url': 'https://example.com/v2',
        'method': 'POST',
      });
    });

    testWidgets('敏感参数不落库且旧记录缺参数快照时禁用重试，绝不静默传空 Map {}', (tester) async {
      // 1. 敏感参数校验：含 apiKey / Bearer token 时不持久化原值且标记 retryable=false
      final sensitive = UiToolArgumentsSnapshot.sanitize({
        'url': 'https://api.example.com',
        'apiKey': 'sk-live-secret-123456',
      });
      expect(sensitive.snapshot, isNull);
      expect(sensitive.retryable, isFalse);

      final bearer = UiToolArgumentsSnapshot.sanitize({
        'header': 'Bearer super-secret-jwt-token',
      });
      expect(bearer.snapshot, isNull);
      expect(bearer.retryable, isFalse);

      // 2. 旧版持久化记录（无 arguments 字段）恢复后禁止点击重试
      final legacyState = UiToolActionState.fromJson({
        'actionId': 'req1',
        'toolName': 'http_request',
        'attempt': 1,
        'idempotencyKey': 'old-key',
        'phase': 'failed',
        'summary': '执行失败',
      });
      expect(legacyState.canRetry, isFalse);
      expect(legacyState.arguments, isNull);

      var retried = false;
      const part = GeneratedUiPart(
        partId: 'p-legacy',
        blockId: 'blk-legacy',
        uiId: 'retry-args',
        title: '参数重试',
        form: 'card',
        rawSource: toolXml,
        status: GeneratedUiStatus.ready,
      );
      await tester.pumpWidget(
        _harness(
          UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            persistedRecord: GeneratedUiStateRecord(
              id: 'rec-legacy',
              conversationId: 'c1',
              messageId: 'm1',
              branchScopeKey: '',
              uiId: 'retry-args',
              blockId: 'blk-legacy',
              revision: 1,
              actionStates: {'req1': legacyState},
              updatedAt: DateTime.now(),
            ),
            onExecuteToolAction:
                (req, {required onProgress, required registerCancel}) async {
                  retried = true;
                  return const UiToolInvocationResult(
                    phase: UiToolActionPhase.succeeded,
                  );
                },
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(retried, isFalse);
    });
  });

  group('PR #44 P2-4：工具数据延迟加载、切分支代际隔离与已成功历史快照冻结', () {
    const dataXml = '''
<phase-ui version="1" id="sales" form="card" title="销售数据">
  <data name="rows" source="tool:tc-data"/>
  <computed name="total" expr="sum(rows, 'amount')"/>
  <Column gap="2">
    <Stat label="总额" value={formatNumber(total, 0)} unit="元"/>
  </Column>
</phase-ui>''';

    testWidgets('UiBlockHost 挂载时区分加载中与缺失，并在 branchToolCalls 延迟到达后自动刷新', (
      tester,
    ) async {
      const part = GeneratedUiPart(
        partId: 'p-sales',
        blockId: 'blk-sales',
        uiId: 'sales',
        title: '销售数据',
        form: 'card',
        rawSource: dataXml,
        status: GeneratedUiStatus.ready,
      );

      // 初始：工具数据异步加载中 -> 显示中性「正在读取」，不误报红字缺失
      await tester.pumpWidget(
        _harness(
          const UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            branchToolCalls: {},
            isToolDataLoading: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('正在读取'), findsOneWidget);
      expect(find.textContaining('不存在或不在当前分支'), findsNothing);

      // 延迟到达：branchToolCalls 传入成功工具记录 -> didUpdateWidget 立即刷新数据与派生 Stat
      final record = ToolCallRecord(
        id: 'tc-data',
        runId: 'r1',
        assistantMessageId: 'm0',
        toolName: 'read_file',
        arguments: const {'path': 'sales.csv'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: 'item,amount\nA,120\nB,280',
        createdAt: DateTime.now(),
        finishedAt: DateTime.now(),
      );

      await tester.pumpWidget(
        _harness(
          UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            branchToolCalls: {'tc-data': record},
            isToolDataLoading: false,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('400'), findsOneWidget);
      expect(find.textContaining('来自 sales.csv · 2 条'), findsOneWidget);
      expect(find.textContaining('正在读取'), findsNothing);
    });

    test(
      'BranchToolCallsTracker 对同长度同末 ID 分支无碰撞，切分支后严格丢弃旧代际异步回执并实时响应状态变更',
      () async {
        final branchAGate = Completer<Stream<Map<String, ToolCallRecord>>>();
        final branchBStream = StreamController<Map<String, ToolCallRecord>>();
        addTearDown(branchBStream.close);

        final watchedBatches = <List<String>>[];
        var notifyCount = 0;
        final tracker = BranchToolCallsTracker(
          watchByIds: (ids) {
            watchedBatches.add(ids);
            if (ids.first == 'tc-a1') return branchAGate.future;
            return Future.value(branchBStream.stream);
          },
          onChanged: () => notifyCount++,
        );
        addTearDown(tracker.dispose);

        List<ChatMessage> makeBranch(String firstId) => [
          ChatMessage(
            id: 'm-$firstId',
            conversationId: 'c1',
            role: ChatRole.assistant,
            parts: [
              ToolCallPart(toolCallId: firstId),
              const ToolCallPart(toolCallId: 'tc-shared-tail'),
              const GeneratedUiPart(
                partId: 'p-ui',
                blockId: 'blk-1',
                uiId: 'sales',
                form: 'card',
                rawSource: dataXml,
                status: GeneratedUiStatus.ready,
              ),
            ],
            createdAt: DateTime.now(),
          ),
        ];

        // 切入分支 A（[tc-a1, tc-shared-tail]）
        tracker.sync(conversationId: 'c1', branch: makeBranch('tc-a1'));
        expect(tracker.isLoading, isTrue);

        // 立即切到分支 B（[tc-b1, tc-shared-tail]，长度与 ids.last 均相同！）
        tracker.sync(conversationId: 'c1', branch: makeBranch('tc-b1'));
        expect(watchedBatches, hasLength(2));
        expect(watchedBatches[0], ['tc-a1', 'tc-shared-tail']);
        expect(watchedBatches[1], ['tc-b1', 'tc-shared-tail']);

        final recBExecuting = ToolCallRecord(
          id: 'tc-b1',
          runId: 'r1',
          assistantMessageId: 'm-tc-b1',
          toolName: 'read_file',
          arguments: const {'path': 'b.csv'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.executing,
          createdAt: DateTime.now(),
        );
        branchBStream.add({'tc-b1': recBExecuting});
        await pumpEventQueue();
        expect(tracker.records['tc-b1']?.status, ToolCallStatus.executing);
        expect(tracker.isLoading, isFalse);

        // 此时让分支 A 的慢查询迟到完成并发出旧分支数据 -> 必须被丢弃！
        final branchAStream =
            StreamController<Map<String, ToolCallRecord>>.broadcast();
        addTearDown(branchAStream.close);
        branchAGate.complete(branchAStream.stream);
        branchAStream.add({
          'tc-a1': recBExecuting.copyWith(
            status: ToolCallStatus.succeeded,
            result: 'old branch data',
          ),
        });
        await pumpEventQueue();
        expect(tracker.records.containsKey('tc-a1'), isFalse);
        expect(tracker.records.containsKey('tc-b1'), isTrue);

        // 分支 B 的记录从 executing 推进到 succeeded 时，tracker 实时刷新
        final prevNotify = notifyCount;
        branchBStream.add({
          'tc-b1': recBExecuting.copyWith(
            status: ToolCallStatus.succeeded,
            result: 'k,v\nx,99',
            finishedAt: DateTime.now(),
          ),
        });
        await pumpEventQueue();
        expect(notifyCount, greaterThan(prevNotify));
        expect(tracker.records['tc-b1']?.status, ToolCallStatus.succeeded);
      },
    );

    test('已成功冻结的历史快照在后续 syncBranchToolCalls 中保持不可变', () {
      final doc = _parseDoc(dataXml);
      final frozen = UiDataSnapshot(
        name: 'rows',
        sourceId: 'tc-data',
        toolName: 'read_file',
        sourceLabel: 'frozen.csv',
        capturedAt: DateTime(2026, 1, 1),
        recordCount: 1,
        data: const [
          {'item': 'Frozen', 'amount': 777},
        ],
      );
      final controller = UiBlockController(
        doc: doc,
        conversationId: 'c1',
        messageId: 'm1',
        branchScopeKey: '',
        blockId: 'blk-frozen',
        initialRecord: GeneratedUiStateRecord(
          id: 'rec-frozen',
          conversationId: 'c1',
          messageId: 'm1',
          branchScopeKey: '',
          uiId: 'sales',
          blockId: 'blk-frozen',
          revision: 1,
          dataSnapshots: {'rows': frozen},
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
      addTearDown(controller.dispose);

      // 后续即使传入空工具映射或不同内容的新记录，已冻结的历史快照也不被覆盖
      controller.syncBranchToolCalls(const {}, isLoading: false);
      controller.syncBranchToolCalls({
        'tc-data': ToolCallRecord(
          id: 'tc-data',
          runId: 'r1',
          assistantMessageId: 'm0',
          toolName: 'read_file',
          arguments: const {'path': 'new.csv'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: 'item,amount\nNew,999',
          createdAt: DateTime.now(),
          finishedAt: DateTime.now(),
        ),
      });

      expect(controller.dataSnapshots['rows']?.sourceLabel, 'frozen.csv');
      expect(controller.computed['total'], 777);
    });
  });

  group('PR #44 P2-5：工具数据解析递归资源预算与显式截断标记', () {
    setUp(() => UiToolDataResolver.clearCache());

    ToolCallRecord succeededRecord(String id, String result, {String? path}) =>
        ToolCallRecord(
          id: id,
          runId: 'r1',
          assistantMessageId: 'm1',
          toolName: 'read_file',
          arguments: {'path': ?path},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: result,
          createdAt: DateTime(2026, 12, 1),
          finishedAt: DateTime(2026, 12, 1),
        );

    test('超大原始 JSON 在解码前按 maxInputBytes 拦断并显式标记 truncated', () {
      const budget = UiToolDataBudget(maxInputBytes: 256);
      final hugeJson = jsonEncode({
        'items': List.generate(40, (i) => {'name': 'row-$i-padding-value'}),
      });
      expect(utf8.encode(hugeJson).length, greaterThan(256));

      final snap = UiToolDataResolver.resolveOne(
        decl: const UiDataDecl(name: 'd', source: 'tool:tc-huge'),
        branchToolCalls: {'tc-huge': succeededRecord('tc-huge', hugeJson)},
        budget: budget,
      );

      expect(snap.error, isNotNull);
      expect(snap.error, contains('超过大小上限'));
      expect(snap.truncated, isTrue);
    });

    test('深嵌套 JSON 严格受 maxDepth / maxNodes / maxMapEntries / maxStringLength 限制并标记 truncated', () {
      const budget = UiToolDataBudget(
        maxDepth: 3,
        maxNodes: 20,
        maxMapEntries: 3,
        maxStringLength: 12,
        maxSnapshotBytes: 2048,
      );

      // 1. 深嵌套对象（6 层 > maxDepth=3）
      Map<String, Object?> deep = {'leaf': 'value'};
      for (var i = 0; i < 6; i++) {
        deep = {'level_$i': deep};
      }
      final deepSnap = UiToolDataResolver.resolveOne(
        decl: const UiDataDecl(name: 'deep', source: 'tool:tc-deep'),
        branchToolCalls: {
          'tc-deep': succeededRecord('tc-deep', jsonEncode(deep)),
        },
        budget: budget,
      );
      expect(deepSnap.error, isNull);
      expect(deepSnap.truncated, isTrue);

      // 2. 宽对象 + 超长字符串
      final wideJson = jsonEncode({
        'k1': 'abcdefghijklmnopqrstuvwxyz',
        'k2': 'ok',
        'k3': 'ok',
        'k4': 'dropped-entry',
        'k5': 'dropped-entry-2',
      });
      final wideSnap = UiToolDataResolver.resolveOne(
        decl: const UiDataDecl(name: 'wide', source: 'tool:tc-wide'),
        branchToolCalls: {'tc-wide': succeededRecord('tc-wide', wideJson)},
        budget: budget,
      );
      expect(wideSnap.error, isNull);
      expect(wideSnap.truncated, isTrue);
      final wideMap = wideSnap.data! as Map<String, Object?>;
      expect(wideMap.length, lessThanOrEqualTo(3));
      expect((wideMap['k1']! as String).length, lessThanOrEqualTo(12));
    });

    testWidgets('超大/超宽 CSV 按预算截断并持久化 truncated 标志，且在 UiBlockHost 来源条显示「已截断」', (
      tester,
    ) async {
      final csvBuf = StringBuffer('c1,c2,c3\n');
      for (var i = 0; i < 250; i++) {
        csvBuf.writeln('name_$i,${'x' * 20},$i');
      }
      final record = succeededRecord(
        'tc-csv',
        csvBuf.toString(),
        path: 'big.csv',
      );

      final snap = UiToolDataResolver.resolveOne(
        decl: const UiDataDecl(name: 'rows', source: 'tool:tc-csv'),
        branchToolCalls: {'tc-csv': record},
      );
      expect(snap.error, isNull);
      expect(snap.truncated, isTrue);
      expect((snap.data! as List).length, 200);

      // 验证 truncated 随 UiDataSnapshot JSON 持久化往返保留
      final roundTrip = UiDataSnapshot.fromJson(snap.toJson());
      expect(roundTrip.truncated, isTrue);

      // 验证 UiBlockHost 数据来源条展示「已截断」
      const xml = '''
<phase-ui version="1" id="csv-ui" form="card" title="大表">
  <data name="rows" source="tool:tc-csv"/>
  <Text text="预览"/>
</phase-ui>''';
      await tester.pumpWidget(
        _harness(
          UiBlockHost(
            part: const GeneratedUiPart(
              partId: 'p-csv',
              blockId: 'blk-csv',
              uiId: 'csv-ui',
              title: '大表',
              form: 'card',
              rawSource: xml,
              status: GeneratedUiStatus.ready,
            ),
            conversationId: 'c1',
            messageId: 'm1',
            branchToolCalls: {'tc-csv': record},
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('已截断'), findsOneWidget);
    });
  });
}
