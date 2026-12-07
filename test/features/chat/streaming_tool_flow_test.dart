import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/command_channel.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/conversation_export.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/commands/android_shell_tool.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/execution/task_activity.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/file_tools.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/shell_tool.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  group('OpenAI Responses 首包即时派发与 Schema 属性顺序', () {
    test('ResponsesSseDecoder 收到 response.output_item.added 后立即产出工具名事件', () async {
      final controller = StreamController<List<int>>();
      final received = <ChatChunk>[];
      final sub = ResponsesSseDecoder.decode(controller.stream)
          .listen(received.add);

      controller.add(
        utf8.encode(
          'data: ${jsonEncode({
            'type': 'response.output_item.added',
            'output_index': 0,
            'item': {'id': 'fc_1', 'type': 'function_call', 'call_id': 'call_1', 'name': 'write_file', 'arguments': ''},
          })}\n\n',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(received.whereType<PartStart>().single.kind, PartKind.toolCall);
      final delta = received.whereType<ToolCallDelta>().single;
      expect(delta.callId, 'call_1');
      expect(delta.toolName, 'write_file');

      await controller.close();
      await sub.cancel();
    });

    test('长参数工具 Schema 将 description 置于长内容字段之前', () {
      List<String> keysOf(Tool tool) =>
          (tool.inputSchema['properties'] as Map<String, dynamic>).keys
              .toList();

      final shellKeys = keysOf(const ShellTool());
      expect(
        shellKeys.indexOf('description'),
        lessThan(shellKeys.indexOf('command')),
      );

      final androidShellKeys = keysOf(
        AndroidShellTool(
          const CommandChannelSnapshot(
            channel: ExecutionChannel.app,
            uid: 10000,
            revision: 'app_v1',
          ),
          () => throw UnimplementedError(),
          () => true,
        ),
      );
      expect(
        androidShellKeys.indexOf('description'),
        lessThan(androidShellKeys.indexOf('command')),
      );

      final writeKeys = keysOf(const WriteFileTool());
      expect(
        writeKeys.indexOf('description'),
        lessThan(writeKeys.indexOf('content')),
      );
      expect(writeKeys.indexOf('path'), lessThan(writeKeys.indexOf('content')));

      final editKeys = keysOf(const EditFileTool());
      expect(
        editKeys.indexOf('description'),
        lessThan(editKeys.indexOf('edits')),
      );

      final httpKeys = keysOf(
        HttpRequestTool(
          fetch: (_) async => const HttpFetchResult(statusCode: 200, body: []),
        ),
      );
      expect(
        httpKeys.indexOf('description'),
        lessThan(httpKeys.indexOf('body')),
      );

      final writeMemoryKeys = keysOf(
        MemoryTool(
          repository: _NoopMemoryRepository(),
          assistants: _NoopAssistantRepository(),
          assistantId: 'a1',
          scope: MemoryScope.assistant,
          sourceMessageId: 'm1',
          write: true,
        ),
      );
      expect(
        writeMemoryKeys.indexOf('description'),
        lessThan(writeMemoryKeys.indexOf('content')),
      );
    });
  });

  group('流式工具预览、预分配 ID 衔接与取消/中断收口', () {
    test('流式期间即时发布工具快照且不提前落库，收口后沿用同一 recordId 无缝衔接', () async {
      final writeTool = RecordingTool(
        name: 'write_file',
        schema: const WriteFileTool().inputSchema,
      );
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([writeTool]),
      );
      final stream = StreamController<ChatChunk>();
      harness.provider.turns.addAll([stream.stream, textTurn('写入完成')]);

      final sendFuture = harness.controller().send('写一个文件');
      await harness.waitUntil(() => stream.hasListener);

      stream.add(const PartStart(partId: 'tool_0', kind: PartKind.toolCall));
      stream.add(
        const ToolCallDelta(
          partId: 'tool_0',
          callId: 'call_write_1',
          toolName: 'write_file',
        ),
      );
      await harness.waitUntil(
        () => harness.container
            .read(chatControllerProvider)
            .streamingParts
            .whereType<ToolCallPart>()
            .isNotEmpty,
      );

      // 仅到达 toolName（参数缓冲仍空）时，界面与任务面板就已能看到工具调用。
      final initialState = harness.container.read(chatControllerProvider);
      expect(
        initialState.streamingParts.whereType<ToolCallPart>(),
        hasLength(1),
      );
      final preallocatedId = initialState.streamingParts
          .whereType<ToolCallPart>()
          .single
          .toolCallId;
      final initialPreview = initialState.streamingToolCalls[preallocatedId];
      expect(initialPreview, isNotNull);
      expect(initialPreview!.toolName, 'write_file');
      expect(initialPreview.isActive, isTrue);

      final activeRunId = (await harness.latestRun()).id;
      final initialActivity = harness.container
          .read(executionControllerProvider.notifier)
          .activityFor(activeRunId);
      expect(initialActivity.phase, TaskPanelPhase.preparingTool);
      expect(initialActivity.status, contains('写入文件'));

      // 推送路径与多行内容，验证实时行数、尾部预览以及数据库节流落库不含未收口工具块。
      stream.add(
        const ToolCallDelta(
          partId: 'tool_0',
          argumentsFragment: '{"description":"生成示例脚本","path":"demo.py","content":"a = 1\\nb = 2\\nc = 3\\nd = 4"}',
        ),
      );
      await harness.waitUntil(
        () =>
            harness.container
                .read(chatControllerProvider)
                .streamingToolCalls[preallocatedId]
                ?.lineCount ==
            4,
      );
      // 等待节流写库（100ms）跑过至少一次，确认数据库不会写入未收口工具记录。
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final midState = harness.container.read(chatControllerProvider);
      final midPreview = midState.streamingToolCalls[preallocatedId]!;
      expect(midPreview.description, '生成示例脚本');
      expect(midPreview.target, 'demo.py');
      expect(midPreview.lineCount, 4);
      expect(midPreview.previewText, 'a = 1\nb = 2\nc = 3\nd = 4');

      // 节流写库期间数据库不写入未收口 ToolCallPart，tool_calls 表仍为空。
      expect(await harness.recordsByCall(), isEmpty);

      stream.add(
        const PartEnd(
          partId: 'tool_0',
          part: ToolCallPart(toolCallId: 'call_write_1'),
        ),
      );
      stream.add(const ResponseEnd());
      await stream.close();
      await sendFuture;

      // 正常收口后，落库的 ToolCallRecord.id 与流式阶段预分配的 id 一致。
      final persisted = (await harness.recordsByCall())['call_write_1']!;
      expect(persisted.id, preallocatedId);
      expect(writeTool.executions, hasLength(1));
    });

    test('任务面板按实际顺序携带思考、正文旁白与工具步骤，正文保留换行', () async {
      final clickTool = RecordingTool(name: 'click_node');
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([clickTool]),
      );
      final stream = StreamController<ChatChunk>();
      // 第二轮保持打开，避免运行收口后活动快照被清理。
      final answer = StreamController<ChatChunk>();
      harness.provider.turns.addAll([stream.stream, answer.stream]);

      final sendFuture = harness.controller().send('把评分最高的加入购物车');
      await harness.waitUntil(() => stream.hasListener);
      final runId = (await harness.latestRun()).id;
      List<TaskStep> steps() => harness.container
          .read(executionControllerProvider.notifier)
          .activityFor(runId)
          .steps;

      stream
        ..add(const PartStart(partId: 'r_0', kind: PartKind.reasoning))
        ..add(const ReasoningDelta(partId: 'r_0', text: '先找到详情页'))
        ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
        ..add(const TextDelta(partId: 'text_0', text: '点开详情页\n再加入购物车'));
      await harness.waitUntil(
        () => steps().any((s) => s.kind == TaskPanelStepKind.text),
      );
      final streamingText = steps().singleWhere(
        (s) => s.kind == TaskPanelStepKind.text,
      );
      expect(streamingText.status, TaskPanelStepStatus.running);
      expect(streamingText.detail, '点开详情页\n再加入购物车');

      stream
        ..add(
          const PartEnd(
            partId: 'r_0',
            part: ReasoningPart(publicText: '先找到详情页', partId: 'r_0'),
          ),
        )
        ..add(
          const PartEnd(
            partId: 'text_0',
            part: TextPart(text: '点开详情页\n再加入购物车', partId: 'text_0'),
          ),
        )
        ..add(const PartStart(partId: 'tool_0', kind: PartKind.toolCall))
        ..add(
          const ToolCallDelta(
            partId: 'tool_0',
            callId: 'call_click_1',
            toolName: 'click_node',
            argumentsFragment: '{}',
          ),
        )
        ..add(
          const PartEnd(
            partId: 'tool_0',
            part: ToolCallPart(toolCallId: 'call_click_1'),
          ),
        )
        ..add(const ResponseEnd());
      await stream.close();
      await harness.waitUntil(() => answer.hasListener);
      expect(clickTool.executions, hasLength(1));
      expect(steps().map((s) => s.kind).take(3), [
        TaskPanelStepKind.thinking,
        TaskPanelStepKind.text,
        TaskPanelStepKind.tool,
      ]);
      expect(
        steps().firstWhere((s) => s.kind == TaskPanelStepKind.text).status,
        TaskPanelStepStatus.succeeded,
      );
      expect(
        steps().firstWhere((s) => s.kind == TaskPanelStepKind.tool).status,
        TaskPanelStepStatus.succeeded,
      );

      await answer.addStream(textTurn('已加入购物车。'));
      await answer.close();
      await sendFuture;
    });

    test(
      '流式写入中途点击停止：不写 tool_calls 表，消息保留 IncompleteToolCallPart 且不进入下一轮模型上下文',
      () async {
        final writeTool = RecordingTool(
          name: 'write_file',
          schema: const WriteFileTool().inputSchema,
        );
        final harness = await ToolLoopHarness.create(
          registry: ToolRegistry([writeTool]),
        );
        final stream = StreamController<ChatChunk>();
        harness.provider.turns.addAll([stream.stream, textTurn('继续处理')]);

        final sendFuture = harness.controller().send('写个长文件');
        await harness.waitUntil(() => stream.hasListener);

        stream.add(const PartStart(partId: 'tool_0', kind: PartKind.toolCall));
        stream.add(
          const ToolCallDelta(
            partId: 'tool_0',
            callId: 'call_cancel_1',
            toolName: 'write_file',
            argumentsFragment: '{"description":"写入业务模块","path":"lib/demo.dart","content":"l1\\nl2\\nl3\\nl4',
          ),
        );
        await harness.waitUntil(
          () => harness.container
              .read(chatControllerProvider)
              .streamingToolCalls
              .values
              .any((c) => c.lineCount == 4),
        );

        harness.controller().stop();
        await sendFuture;
        await stream.close();

        expect(writeTool.executions, isEmpty);
        expect(await harness.recordsByCall(), isEmpty);

        final run = await harness.latestRun();
        expect(run.status, RunStatus.stopped);

        final assistant = (await harness.branch())
            .where((m) => m.role == ChatRole.assistant)
            .last;
        expect(assistant.status, MessageStatus.cancelled);
        expect(assistant.hasVisibleContent, isTrue);

        final incomplete = assistant.parts
            .whereType<IncompleteToolCallPart>()
            .single;
        expect(incomplete.toolName, 'write_file');
        expect(incomplete.reason, IncompleteToolCallReason.cancelled);
        expect(incomplete.description, '写入业务模块');
        expect(incomplete.target, 'lib/demo.dart');
        expect(incomplete.lineCount, 4);

        // JSON 序列化往返与 Markdown 导出均正常。
        final roundTrip = decodeMessageParts(
          jsonDecode(encodeMessageParts(assistant.parts)),
        ).whereType<IncompleteToolCallPart>().single;
        expect(roundTrip.lineCount, 4);
        expect(roundTrip.reason, IncompleteToolCallReason.cancelled);

        final conversations = await harness.conversations();
        final thread = await conversations.getThread(harness.conversationId()!);
        final markdown = conversationMarkdown(
          thread!,
          toolCalls: const {},
          attachments: const [],
          exportedAt: DateTime(2026, 12, 7),
        );
        expect(markdown, contains('已取消生成'));
        expect(markdown, contains('4 行'));

        // 下一轮继续发送消息：IncompleteToolCallPart 不进入发给模型的 ResolvedToolCall。
        await harness.controller().send('换个方案');
        final nextRequest = harness.provider.requests.last;
        final sentToolCalls = nextRequest.messages
            .expand((m) => m.parts)
            .whereType<ResolvedToolCall>()
            .toList();
        expect(sentToolCalls, isEmpty);
      },
    );

    test('流式生成命令工具中途异常中断：保留 interrupted 痕迹且不记录行数', () async {
      final shellTool = RecordingTool(name: 'shell');
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([shellTool]),
        retryPolicy: const ModelRetryPolicy(maxRetries: 0),
      );
      final stream = StreamController<ChatChunk>();
      harness.provider.turns.add(stream.stream);

      final sendFuture = harness.controller().send('跑一下命令');
      await harness.waitUntil(() => stream.hasListener);

      stream.add(const PartStart(partId: 'tool_0', kind: PartKind.toolCall));
      stream.add(
        const ToolCallDelta(
          partId: 'tool_0',
          callId: 'call_shell_1',
          toolName: 'shell',
          argumentsFragment: '{"description":"检查工作区状态","command":"git st',
        ),
      );
      await harness.waitUntil(
        () => harness.container
            .read(chatControllerProvider)
            .streamingToolCalls
            .values
            .any((c) => c.description == '检查工作区状态'),
      );
      // 没有 normal finish 直接关闭流 → incompleteResponse 失败。
      await stream.close();
      await sendFuture;

      expect(shellTool.executions, isEmpty);
      expect(await harness.recordsByCall(), isEmpty);

      final assistant = (await harness.branch())
          .where((m) => m.role == ChatRole.assistant)
          .last;
      expect(assistant.status, MessageStatus.failed);
      final incomplete = assistant.parts
          .whereType<IncompleteToolCallPart>()
          .single;
      expect(incomplete.toolName, 'shell');
      expect(incomplete.description, '检查工作区状态');
      expect(incomplete.target, isNull);
      expect(incomplete.lineCount, 0);
      expect(incomplete.reason, IncompleteToolCallReason.interrupted);
    });

    test('单轮多个流式工具调用时仅最新工具保持 isActive 焦点', () async {
      final writeTool = RecordingTool(name: 'write_file');
      final shellTool = RecordingTool(name: 'shell');
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([writeTool, shellTool]),
      );
      final stream = StreamController<ChatChunk>();
      harness.provider.turns.addAll([stream.stream, textTurn('全部完成')]);

      final sendFuture = harness.controller().send('写文件并执行');
      await harness.waitUntil(() => stream.hasListener);

      stream.add(const PartStart(partId: 'tool_0', kind: PartKind.toolCall));
      stream.add(
        const ToolCallDelta(
          partId: 'tool_0',
          callId: 'call_1',
          toolName: 'write_file',
          argumentsFragment: '{"path":"a.txt","content":"1\\n2\\n3"}',
        ),
      );
      stream.add(const PartStart(partId: 'tool_1', kind: PartKind.toolCall));
      stream.add(
        const ToolCallDelta(
          partId: 'tool_1',
          callId: 'call_2',
          toolName: 'shell',
          argumentsFragment: '{"description":"校验文件","command":"cat a.txt"}',
        ),
      );
      await harness.waitUntil(
        () =>
            harness.container
                .read(chatControllerProvider)
                .streamingParts
                .whereType<ToolCallPart>()
                .length ==
            2,
      );

      final state = harness.container.read(chatControllerProvider);
      final ids = state.streamingParts
          .whereType<ToolCallPart>()
          .map((p) => p.toolCallId)
          .toList();
      expect(ids, hasLength(2));
      expect(state.streamingToolCalls[ids[0]]!.isActive, isFalse);
      expect(state.streamingToolCalls[ids[1]]!.isActive, isTrue);

      stream.add(const ResponseEnd());
      await stream.close();
      await sendFuture;
    });
  });
}

class _NoopMemoryRepository implements MemoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _NoopAssistantRepository implements AssistantRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
