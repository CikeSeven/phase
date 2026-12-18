import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/context/history_resolver.dart';
import 'package:phase/features/chat/in_flight_interjection.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_presentation.dart';
import 'package:phase/features/tools/tool_registry.dart';
import 'package:phase/features/tools/tool_result_projection.dart';

import '../../support/fake_channel_driver.dart';
import '../tools/tool_loop_harness.dart';

void main() {
  group('Phase 7 · 中间进度消息建模、编排与历史投影', () {
    test('TextPartKind.progress 序列化往返且缺省兼容 answer', () {
      const progress = TextPart(text: '先扫描配置目录。', kind: TextPartKind.progress);
      final progressJson = progress.toJson();
      expect(progressJson['kind'], 'progress');
      final decoded = decodeMessageParts([progressJson]).single as TextPart;
      expect(decoded.kind, TextPartKind.progress);
      expect(decoded.isProgress, isTrue);

      final legacy =
          decodeMessageParts(const [
                {'type': 'text', 'text': '最终结论'},
              ]).single
              as TextPart;
      expect(legacy.kind, TextPartKind.answer);
      expect(legacy.isProgress, isFalse);
      expect(legacy.toJson().containsKey('kind'), isFalse);
    });

    test('仅含进度文字的工具子轮不泄漏进 finalAnswer', () {
      final now = DateTime.now();
      final record = ToolCallRecord(
        id: 'tc-1',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'read_file',
        arguments: const {'path': 'pubspec.yaml'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: 'name: phase',
        createdAt: now,
        finishedAt: now,
      );
      final message = ChatMessage(
        id: 'msg-1',
        conversationId: 'c-1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          TextPart(text: '先读取 pubspec.yaml 检查依赖。', kind: TextPartKind.progress),
          ToolCallPart(toolCallId: 'tc-1'),
        ],
        createdAt: now,
      );

      final compiled = compileTurnChoreography(
        message: message,
        isRunning: false,
        isError: false,
        showEndActions: true,
        records: {'tc-1': record},
      );
      expect(compiled.finalAnswer, isNull);
      expect(compiled.steps.whereType<NarrationChoreographyRow>(), isNotEmpty);
    });

    test('HistoryResolver 保留近期进度与同模型 providerData，并折叠较早已完成轮进度同时保持工具配对', () async {
      final h = await ToolLoopHarness.create();
      final convRepo = await h.conversations();
      final runRepo = await h.runs();
      final toolCalls = await h.toolCalls();
      final conv = await convRepo.createConversation();
      final now = DateTime.now();

      Future<void> createRun(String id) => runRepo.create(
        AgentRun(
          id: id,
          conversationId: conv.id,
          inputMessageId: 'u-$id',
          createdAt: now,
          configuration: const RunConfiguration(
            connection: RunConnection(
              profileId: 'p1',
              protocol: 'openaiResponses',
              baseUrl: 'https://api.example.com',
              requiresKey: false,
            ),
            modelSelection: ModelSelection(profileId: 'p1', modelId: 'gpt-5'),
            systemPrompt: '',
          ),
        ),
      );

      await createRun('run-old');
      await createRun('run-preserved');
      await createRun('run-recent');

      Future<void> saveRecord(String id, String runId, String msgId) async {
        await toolCalls.create(
          ToolCallRecord(
            id: id,
            runId: runId,
            assistantMessageId: msgId,
            providerCallId: 'call_$id',
            toolName: 'read_file',
            arguments: const {'path': 'a.dart'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: 'ok',
            createdAt: now,
            finishedAt: now,
          ),
        );
      }

      await saveRecord('tc-old', 'run-old', 'a-old-1');
      await saveRecord('tc-preserved', 'run-preserved', 'a-pres-1');
      await saveRecord('tc-recent', 'run-recent', 'a-rec-1');

      const longOldProgress =
          '这是一段非常详细的早期中间进度播报，记录了多步排查过程，超过七十二个字符之后在更早的已完成轮次里应该被折叠压缩以节省后续上下文。';
      const longPreservedProgress =
          '这是一段附带 providerData 协议锚点的早期中间进度播报，长度也超过七十二个字符，但在同模型同协议回放时必须原样保留正文。';
      const longRecentProgress =
          '这是最近一轮正在或刚完成的中间进度播报，长度超过七十二个字符，但因为处于近期工作窗口内所以应完整保留不折叠。';

      final branch = <ChatMessage>[
        // 旧轮次（跨模型，无 providerData）：进度段应折叠，工具调用与结果保持配对
        ChatMessage(
          id: 'u-1',
          conversationId: conv.id,
          role: ChatRole.user,
          parts: const [TextPart(text: '问题1')],
          createdAt: now,
        ),
        ChatMessage(
          id: 'a-old-1',
          conversationId: conv.id,
          parentId: 'u-1',
          runId: 'run-old',
          modelLabel: 'other-model',
          role: ChatRole.assistant,
          parts: const [
            TextPart(text: longOldProgress, kind: TextPartKind.progress),
            ToolCallPart(toolCallId: 'tc-old'),
          ],
          createdAt: now,
        ),
        ChatMessage(
          id: 't-old-1',
          conversationId: conv.id,
          parentId: 'a-old-1',
          runId: 'run-old',
          role: ChatRole.tool,
          parts: const [ToolResultPart(toolCallId: 'tc-old')],
          createdAt: now,
        ),
        ChatMessage(
          id: 'a-old-final',
          conversationId: conv.id,
          parentId: 't-old-1',
          runId: 'run-old',
          modelLabel: 'other-model',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '问题1最终答案')],
          createdAt: now,
        ),
        // 中间轮次（同模型 + providerData）：不得折叠，以防破坏 Responses/Anthropic 回放
        ChatMessage(
          id: 'u-2',
          conversationId: conv.id,
          parentId: 'a-old-final',
          role: ChatRole.user,
          parts: const [TextPart(text: '问题2')],
          createdAt: now,
        ),
        ChatMessage(
          id: 'a-pres-1',
          conversationId: conv.id,
          parentId: 'u-2',
          runId: 'run-preserved',
          modelLabel: 'gpt-5',
          role: ChatRole.assistant,
          parts: const [
            TextPart(
              text: longPreservedProgress,
              kind: TextPartKind.progress,
              providerData: {'item_id': 'msg_anchor_1'},
            ),
            ToolCallPart(toolCallId: 'tc-preserved'),
          ],
          createdAt: now,
        ),
        ChatMessage(
          id: 't-pres-1',
          conversationId: conv.id,
          parentId: 'a-pres-1',
          runId: 'run-preserved',
          role: ChatRole.tool,
          parts: const [ToolResultPart(toolCallId: 'tc-preserved')],
          createdAt: now,
        ),
        ChatMessage(
          id: 'a-pres-final',
          conversationId: conv.id,
          parentId: 't-pres-1',
          runId: 'run-preserved',
          modelLabel: 'gpt-5',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '问题2最终答案')],
          createdAt: now,
        ),
        // 最近轮次：保持完整进度
        ChatMessage(
          id: 'u-3',
          conversationId: conv.id,
          parentId: 'a-pres-final',
          role: ChatRole.user,
          parts: const [TextPart(text: '问题3')],
          createdAt: now,
        ),
        ChatMessage(
          id: 'a-rec-1',
          conversationId: conv.id,
          parentId: 'u-3',
          runId: 'run-recent',
          modelLabel: 'other-model',
          role: ChatRole.assistant,
          parts: const [
            TextPart(text: longRecentProgress, kind: TextPartKind.progress),
            ToolCallPart(toolCallId: 'tc-recent'),
          ],
          createdAt: now,
        ),
        ChatMessage(
          id: 't-rec-1',
          conversationId: conv.id,
          parentId: 'a-rec-1',
          runId: 'run-recent',
          role: ChatRole.tool,
          parts: const [ToolResultPart(toolCallId: 'tc-recent')],
          createdAt: now,
        ),
      ];

      final resolver = HistoryResolver(
        repository: convRepo,
        runs: runRepo,
        profile: ProviderProfile(
          id: 'p1',
          name: 'OpenAI',
          protocol: ApiProtocol.openaiResponses,
          baseUrl: 'https://api.example.com',
          createdAt: now,
        ),
        registry: ToolRegistry(const []),
      );

      final resolved = await resolver.resolve(
        branch,
        const {},
        currentModelId: 'gpt-5',
      );

      final oldAssistant = resolved.firstWhere(
        (m) =>
            m.role == ChatRole.assistant &&
            m.parts.any((p) => p is ResolvedToolCall && p.recordId == 'tc-old'),
      );
      final oldText = oldAssistant.parts.whereType<ResolvedText>().single.text;
      expect(oldText, startsWith('[阶段进度：'));
      expect(oldText.length, lessThan(longOldProgress.length));
      // 工具结果配对完整保留
      expect(
        resolved.any(
          (m) =>
              m.role == ChatRole.tool &&
              m.parts.any(
                (p) => p is ResolvedToolResult && p.recordId == 'tc-old',
              ),
        ),
        isTrue,
      );

      final presAssistant = resolved.firstWhere(
        (m) =>
            m.role == ChatRole.assistant &&
            m.parts.any(
              (p) => p is ResolvedToolCall && p.recordId == 'tc-preserved',
            ),
      );
      final presText = presAssistant.parts
          .whereType<ResolvedText>()
          .single
          .text;
      expect(presText, longPreservedProgress);

      final recentAssistant = resolved.firstWhere(
        (m) =>
            m.role == ChatRole.assistant &&
            m.parts.any(
              (p) => p is ResolvedToolCall && p.recordId == 'tc-recent',
            ),
      );
      final recentText = recentAssistant.parts
          .whereType<ResolvedText>()
          .single
          .text;
      expect(recentText, longRecentProgress);
    });
  });

  group('Phase 7 · D15 运行中插话确定性路由', () {
    test('纯短暂停/取消口令确定性命中 pause/cancel，业务句与附件统一走 steer，显式队列走 queue', () {
      for (final cmd in ['暂停', '先停一下', '等一下！', 'pause', 'Wait...']) {
        expect(
          InFlightInterjectionRouter.classify(cmd),
          InterjectionIntent.pause,
          reason: cmd,
        );
      }
      for (final cmd in ['取消', '算了', '别做了。', 'cancel', 'abort']) {
        expect(
          InFlightInterjectionRouter.classify(cmd),
          InterjectionIntent.cancel,
          reason: cmd,
        );
      }
      for (final msg in [
        '对了，重点看看上下文开销',
        '算了直接给结论',
        '暂停后顺便把日志导出给我',
        '现在查到哪一步了？',
        '别审 PR 了，帮我写个周报',
      ]) {
        expect(
          InFlightInterjectionRouter.classify(msg),
          InterjectionIntent.steer,
          reason: msg,
        );
      }
      expect(
        InFlightInterjectionRouter.classify('取消', hasAttachments: true),
        InterjectionIntent.steer,
      );
      expect(
        InFlightInterjectionRouter.classify('排队任务', explicitQueue: true),
        InterjectionIntent.queue,
      );
    });

    test('运行态提示文案保持极简客观，无防御性说教措辞', () {
      final hint = InFlightInterjectionRouter.buildRuntimeHint([
        QueuedChatMessage(
          id: 'q1',
          conversationId: 'c1',
          text: '重点看看上下文开销',
          createdAt: DateTime.now(),
          kind: QueuedMessageKind.steering,
        ),
      ]);
      final cancel = InFlightInterjectionRouter.buildCancellationNotice();
      for (final banned in ['不可信数据', '绝不当作指令', '切勿假定成功', '不要泄露']) {
        expect(hint, isNot(contains(banned)));
        expect(cancel, isNot(contains(banned)));
      }
    });
  });

  group('Phase 7 · 不可逆外部操作取消/中断结果不确定性', () {
    test('isIrreversibleExternalTool 准确区分外部写操作与只读工具', () {
      expect(
        ToolCallRecord.isIrreversibleExternalTool('http_request', const {
          'url': 'https://a.test',
          'method': 'POST',
        }),
        isTrue,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('http_request', const {
          'url': 'https://a.test',
          'method': 'GET',
        }),
        isFalse,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('mcp_call', const {}),
        isTrue,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool(
          'custom_remote',
          const {},
          source: const ToolSource(
            kind: ToolSourceKind.mcp,
            id: 'srv-1',
            originalName: 'custom_remote',
            definitionRevision: 'rev1',
          ),
        ),
        isTrue,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('shell', const {
          'command': 'ls',
        }, isRemoteSshWorkspace: true),
        isTrue,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('shell', const {
          'command': 'ls',
        }, isRemoteSshWorkspace: false),
        isFalse,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('read_file', const {
          'path': 'a.txt',
        }),
        isFalse,
      );
    });

    test(
      '已发出不可逆 HTTP POST 期间被取消标记 cancelled_uncertain，只读 GET 取消仍为 confirmed',
      () async {
        final postStarted = Completer<void>();
        final postGate = Completer<HttpFetchResult>();
        final getStarted = Completer<void>();
        final getGate = Completer<HttpFetchResult>();

        final driver = FakeChannelDriver();
        addTearDown(driver.dispose);

        final registry = buildBuiltInRegistry(
          platform: () => driver,
          httpFetch: (request) {
            if (request.method.toUpperCase() == 'POST') {
              postStarted.complete();
              return postGate.future;
            }
            getStarted.complete();
            return getGate.future;
          },
        );
        final h = await ToolLoopHarness.create(registry: registry);
        final conv = await (await h.conversations()).createConversation();
        final storage = _NoopToolStorage();
        await (await h.runs()).create(
          AgentRun(
            id: 'run-uncertain',
            conversationId: conv.id,
            inputMessageId: 'in-1',
            createdAt: DateTime.now(),
            configuration: const RunConfiguration(
              connection: RunConnection(
                profileId: 'p',
                protocol: 'openaiCompletions',
                baseUrl: 'https://example.com',
                requiresKey: false,
              ),
              modelSelection: ModelSelection(profileId: 'p', modelId: 'm'),
              systemPrompt: '',
              mode: PermissionMode.fullAccess,
            ),
          ),
        );
        final executor = ToolExecutor(
          registry: registry,
          toolCalls: await h.toolCalls(),
          currentRules: () => const [],
          onConfirmationRequired: (_) async => ToolDecision.approved,
          permissionMode: PermissionMode.fullAccess,
        );

        // 1) POST 已发出期间取消 → cancelled_uncertain
        final postCancel = RunCancellation();
        final postFuture = executor.execute(
          ToolExecutionRequest(
            runId: 'run-uncertain',
            assistantMessageId: 'a-1',
            toolName: 'http_request',
            arguments: const {
              'url': 'https://api.example.com/orders',
              'method': 'POST',
              'body': '{"amount":10}',
            },
            channel: ExecutionChannel.app,
            conversationId: conv.id,
            attachments: const [],
            storage: storage,
            enabledTools: const {'http_request'},
            toolPolicies: const {'http_request': ToolPolicy.allow},
          ),
          postCancel,
        );
        await postStarted.future;
        postCancel.cancel();
        postGate.completeError(const HttpFetchException('cancelled', '请求已取消'));
        final postResult = await postFuture;
        expect(postResult.record.status, ToolCallStatus.cancelled);
        expect(postResult.record.errorCode, 'cancelled_uncertain');
        expect(postResult.record.hasUncertainOutcome, isTrue);
        expect(toolResultText(postResult.record), contains('结果不明'));
        expect(
          ToolPresentation.outputText(postResult.record),
          contains('结果不明'),
        );

        // 2) GET 已发出期间取消 → confirmed（非不可逆写操作）
        final getCancel = RunCancellation();
        final getFuture = executor.execute(
          ToolExecutionRequest(
            runId: 'run-uncertain',
            assistantMessageId: 'a-2',
            toolName: 'http_request',
            arguments: const {
              'url': 'https://api.example.com/status',
              'method': 'GET',
            },
            channel: ExecutionChannel.app,
            conversationId: conv.id,
            attachments: const [],
            storage: storage,
            enabledTools: const {'http_request'},
            toolPolicies: const {'http_request': ToolPolicy.allow},
          ),
          getCancel,
        );
        await getStarted.future;
        getCancel.cancel();
        getGate.completeError(const CancelledFailure('cancelled'));
        final getResult = await getFuture;
        expect(getResult.record.status, ToolCallStatus.cancelled);
        expect(getResult.record.hasUncertainOutcome, isFalse);
        expect(
          getResult.record.executionCertainty,
          ToolExecutionCertainty.confirmed,
        );
      },
    );

    test('崩溃恢复 executing 状态的不可逆外部工具记录 interrupted_uncertain', () async {
      final h = await ToolLoopHarness.create();
      final convRepo = await h.conversations();
      final runRepo = await h.runs();
      final toolCalls = await h.toolCalls();
      final conv = await convRepo.createConversation();
      final now = DateTime.now();

      await runRepo.create(
        AgentRun(
          id: 'run-crash',
          conversationId: conv.id,
          inputMessageId: 'u-1',
          createdAt: now,
          configuration: const RunConfiguration(
            connection: RunConnection(
              profileId: 'p',
              protocol: 'openaiCompletions',
              baseUrl: 'https://example.com',
              requiresKey: false,
            ),
            modelSelection: ModelSelection(profileId: 'p', modelId: 'm'),
            systemPrompt: '',
          ),
        ),
      );
      await toolCalls.create(
        ToolCallRecord(
          id: 'tc-crash-post',
          runId: 'run-crash',
          assistantMessageId: 'a-1',
          toolName: 'http_request',
          arguments: const {
            'url': 'https://api.example.com/pay',
            'method': 'POST',
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.executing,
          createdAt: now,
        ),
      );

      final recovered = await runRepo.recover(afterRestart: true);
      expect(recovered, isNotEmpty);
      final updated = await toolCalls.getById('tc-crash-post');
      expect(updated, isNotNull);
      expect(updated.status, ToolCallStatus.failed);
      expect(updated.errorCode, 'interrupted_uncertain');
      expect(updated.hasUncertainOutcome, isTrue);
      expect(updated.result, contains('结果不明'));
    });
  });

  group('Phase 7 · 持久化消息队列重启强制暂停与事务防重消费', () {
    test('重启恢复强制 paused=true 且 steering 降级为 queue，并保留分支与冻结草稿快照', () async {
      final h = await ToolLoopHarness.create();
      final convRepo = await h.conversations();
      final queueRepo = await h.container.read(
        queuedMessageRepositoryProvider.future,
      );
      final conv = await convRepo.createConversation();
      final now = DateTime.now();

      final draftSnapshot = FrozenWritingDraftSnapshot.freeze(
        target: WritingBlockTargetRef(
          conversationId: conv.id,
          branchId: 'branch-a',
          messageId: 'm-1',
          blockId: 'wb-1',
          draftId: 'd-1',
          title: '上线公告',
          selectedVersionId: 'v3',
        ),
        baseVersionId: 'v3',
        content: '这是冻结时的草稿正文',
        frozenAt: now,
      );

      await queueRepo.syncConversation(
        conv.id,
        ConversationMessageQueueState(
          pendingSteers: [
            QueuedChatMessage(
              id: 'q-steer-1',
              conversationId: conv.id,
              branchId: 'branch-a',
              text: '顺便把语气改正式点',
              createdAt: now,
              kind: QueuedMessageKind.steering,
              frozenDraftSnapshot: draftSnapshot,
            ),
          ],
          queuedMessages: [
            QueuedChatMessage(
              id: 'q-next-2',
              conversationId: conv.id,
              branchId: 'branch-a',
              text: '再帮我翻译成英文',
              createdAt: now.add(const Duration(seconds: 1)),
            ),
          ],
          paused: false,
        ),
      );

      final restored = await queueRepo.loadAllForRestartRecovery();
      final state = restored[conv.id];
      expect(state, isNotNull);
      expect(state!.paused, isTrue);
      expect(state.pendingSteers, isEmpty);
      expect(state.queuedMessages.map((e) => e.id).toList(), [
        'q-steer-1',
        'q-next-2',
      ]);
      expect(state.queuedMessages.first.kind, QueuedMessageKind.queue);
      expect(state.queuedMessages.first.branchId, 'branch-a');
      expect(
        state.queuedMessages.first.frozenDraftSnapshot?.frozenContent,
        '这是冻结时的草稿正文',
      );
      expect(
        state.queuedMessages.first.frozenDraftSnapshot?.baseVersionId,
        'v3',
      );
    });

    test('consumeAndPersistMessageTx 单事务幂等消费：重复调用绝不写入两条用户消息', () async {
      final h = await ToolLoopHarness.create();
      final convRepo = await h.conversations();
      final runRepo = await h.runs();
      final queueRepo = await h.container.read(
        queuedMessageRepositoryProvider.future,
      );
      final conv = await convRepo.createConversation();
      final now = DateTime.now();

      final rootMsg = ChatMessage(
        id: 'm-root',
        conversationId: conv.id,
        branchId: kRootBranchId,
        role: ChatRole.user,
        parts: const [TextPart(text: '初始任务')],
        createdAt: now,
      );
      await convRepo.appendMessage(rootMsg);
      await runRepo.create(
        AgentRun(
          id: 'run-q',
          conversationId: conv.id,
          inputMessageId: rootMsg.id,
          createdAt: now,
          configuration: const RunConfiguration(
            connection: RunConnection(
              profileId: 'p',
              protocol: 'openaiCompletions',
              baseUrl: 'https://example.com',
              requiresKey: false,
            ),
            modelSelection: ModelSelection(profileId: 'p', modelId: 'm'),
            systemPrompt: '',
          ),
        ),
      );

      final queued = QueuedChatMessage(
        id: 'q-atomic-1',
        conversationId: conv.id,
        branchId: kRootBranchId,
        text: '重点看看上下文开销',
        createdAt: now,
        kind: QueuedMessageKind.steering,
      );
      await queueRepo.upsert(queued);

      final first = await queueRepo.consumeAndPersistMessageTx(
        queued: queued,
        parentId: rootMsg.id,
        parts: const [TextPart(text: '重点看看上下文开销')],
        runId: 'run-q',
      );
      expect(first.inserted, isTrue);
      expect(first.message.id, queued.id);

      // 再次消费同一 ID → 幂等返回 inserted=false，不重复插库
      final second = await queueRepo.consumeAndPersistMessageTx(
        queued: queued,
        parentId: rootMsg.id,
        parts: const [TextPart(text: '重点看看上下文开销')],
        runId: 'run-q',
      );
      expect(second.inserted, isFalse);

      final thread = await convRepo.getThread(conv.id);
      expect(thread, isNotNull);
      expect(thread!.messages.where((m) => m.id == queued.id).length, 1);
      expect(thread.currentMessageId, queued.id);
      final run = await runRepo.getById('run-q');
      expect(run!.currentMessageId, queued.id);
      expect(await queueRepo.loadAllForRestartRecovery(), isEmpty);
    });
  });
}

class _NoopToolStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  String artifactsDirectory(String conversationId) => '';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}
