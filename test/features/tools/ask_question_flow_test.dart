import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/subagent/subagent_definition.dart';
import 'package:phase/features/tools/ask_question_models.dart';
import 'package:phase/features/tools/ask_question_tool.dart';
import 'package:phase/features/tools/tool_output_presentation.dart';

import 'run_recovery_fixture.dart';
import 'tool_loop_harness.dart';

void main() {
  group('ask_question 参数规范化与校验', () {
    test('宽容解析字符串选项、下划线 multi_select、自动去重 id 与数量上限', () {
      final normalized = normalizeAskQuestions({
        'questions': [
          {
            'id': 'dup',
            'header': ' 方案 ',
            'question': '  选择实现方向？  ',
            'multi_select': true,
            'options': [
              '轻量版',
              {'label': '轻量版', 'description': '重复应忽略'},
              {'label': '完整版', 'description': '带草稿保存'},
            ],
          },
          {'id': 'dup', 'question': '补充说明？'},
          {'question': '第三题？'},
          {'question': '第四题？'},
          {'question': '超出上限的第五题？'},
        ],
      });

      expect(normalized, hasLength(4));
      expect(normalized[0].id, 'dup');
      expect(normalized[0].header, '方案');
      expect(normalized[0].question, '选择实现方向？');
      expect(normalized[0].multiSelect, isTrue);
      expect(normalized[0].options.map((o) => o.label), ['轻量版', '完整版']);
      expect(normalized[0].options[1].description, '带草稿保存');
      expect(normalized[1].id, 'q2');
      expect(normalized[2].id, 'q3');
      expect(normalized[3].id, 'q4');
    });

    test('空数组、超额题目与空白题干被校验拒绝', () {
      const tool = AskQuestionTool();
      expect(tool.validateArguments({'questions': []}), isNotNull);
      expect(
        tool.validateArguments({
          'questions': [
            for (var i = 0; i < 5; i++) {'question': '第 $i 题'},
          ],
        }),
        isNotNull,
      );
      expect(
        tool.validateArguments({
          'questions': [
            {'question': '   '},
          ],
        }),
        isNotNull,
      );
      expect(
        tool.validateArguments({
          'questions': [
            {'question': '确定要继续吗？'},
          ],
        }),
        isNull,
      );
    });

    test('子代理禁止调用 ask_question', () {
      expect(subagentForbiddenTools, contains(AskQuestionTool.toolName));
    });
  });

  group('ask_question 真实工具循环端到端', () {
    test('主流程：提问挂起同轮后续工具，提交回答后结构化回传并继续生成', () async {
      final h = await ToolLoopHarness.create();
      final args = jsonEncode({
        'questions': [
          {
            'id': 'arch',
            'header': '架构',
            'question': '偏好哪种方案？',
            'options': [
              {'label': '方案 A', 'description': '简单直接'},
              {'label': '方案 B', 'description': '扩展性强'},
            ],
          },
        ],
      });
      h.provider.turns.addAll([
        multiToolTurn([
          (callId: 'ask-1', toolName: 'ask_question', arguments: args),
          (callId: 'after-1', toolName: 'system_info', arguments: '{}'),
        ]),
        textTurn('收到，将按方案 B 推进。'),
      ]);

      final sending = h.controller().send('帮我设计功能');
      await h.waitUntil(
        () => h.container
            .read(executionControllerProvider)
            .userQuestions
            .isNotEmpty,
      );

      // 等待回答期间：运行处于 awaitingUser，同轮后续调用保持 prepared 不提前执行。
      expect((await h.latestRun()).status, RunStatus.awaitingUser);
      final midRecords = await h.recordsByCall();
      expect(midRecords['ask-1']!.status, ToolCallStatus.executing);
      expect(midRecords['after-1']!.status, ToolCallStatus.prepared);

      final pending = h.container
          .read(executionControllerProvider)
          .activeQuestion!;
      expect(pending.questions.single.id, 'arch');

      // 错误 runId 不应误结算。
      expect(
        h.container
            .read(executionControllerProvider.notifier)
            .submitQuestionAnswer(
              'wrong-run',
              pending.toolCallId,
              const AskQuestionResponse.dismissed(),
            ),
        isFalse,
      );

      final accepted = h.container
          .read(executionControllerProvider.notifier)
          .submitQuestionAnswer(
            pending.runId,
            pending.toolCallId,
            const AskQuestionResponse.answered([
              AskQuestionAnswer(
                id: 'arch',
                question: '偏好哪种方案？',
                selected: ['方案 B'],
              ),
            ]),
          );
      expect(accepted, isTrue);

      await sending;

      expect((await h.latestRun()).status, RunStatus.completed);
      final finalRecords = await h.recordsByCall();
      final askRecord = finalRecords['ask-1']!;
      expect(askRecord.status, ToolCallStatus.succeeded);
      expect(finalRecords['after-1']!.status, ToolCallStatus.succeeded);

      final parsed = AskQuestionResponse.tryParseResultJson(askRecord.result);
      expect(parsed, isNotNull);
      expect(parsed!.isAnswered, isTrue);
      expect(parsed.answers.single.selected, ['方案 B']);

      // 纯文本投影不暴露原始 JSON 键。
      final readable = presentToolOutput(askRecord, askRecord.result!);
      expect(readable, contains('偏好哪种方案？'));
      expect(readable, contains('方案 B'));
      expect(readable, isNot(contains('"selected"')));
      expect(
        h.container.read(executionControllerProvider).userQuestions,
        isEmpty,
      );
    });

    test('用户选择不回答时以正常回执交回模型，不标记为失败', () async {
      final h = await ToolLoopHarness.create();
      final args = jsonEncode({
        'questions': [
          {'id': 'q1', 'question': '是否指定颜色？'},
        ],
      });
      h.provider.turns.addAll([
        toolTurn(
          callId: 'ask-dismiss',
          toolName: 'ask_question',
          arguments: args,
        ),
        textTurn('好的，使用默认配色。'),
      ]);

      final sending = h.controller().send('改一下主题');
      await h.waitUntil(
        () =>
            h.container.read(executionControllerProvider).activeQuestion !=
            null,
      );
      final pending = h.container
          .read(executionControllerProvider)
          .activeQuestion!;
      h.container
          .read(executionControllerProvider.notifier)
          .submitQuestionAnswer(
            pending.runId,
            pending.toolCallId,
            const AskQuestionResponse.dismissed(),
          );
      await sending;

      final record = (await h.recordsByCall())['ask-dismiss']!;
      expect(record.status, ToolCallStatus.succeeded);
      final parsed = AskQuestionResponse.tryParseResultJson(record.result);
      expect(parsed?.isDismissed, isTrue);
      expect(presentToolOutput(record, record.result!), '已选择不回答');
    });

    test('等待回答期间停止任务时按取消收口并清理挂起问题', () async {
      final h = await ToolLoopHarness.create();
      final args = jsonEncode({
        'questions': [
          {'id': 'q1', 'question': '确认执行吗？'},
        ],
      });
      h.provider.turns.add(
        toolTurn(callId: 'ask-stop', toolName: 'ask_question', arguments: args),
      );

      final sending = h.controller().send('继续操作');
      await h.waitUntil(
        () =>
            h.container.read(executionControllerProvider).activeQuestion !=
            null,
      );
      final pending = h.container
          .read(executionControllerProvider)
          .activeQuestion!;
      h.container
          .read(executionControllerProvider.notifier)
          .stopRun(pending.runId);
      await sending;

      expect((await h.latestRun()).status, RunStatus.stopped);
      expect(
        (await h.recordsByCall())['ask-stop']!.status,
        ToolCallStatus.cancelled,
      );
      expect(
        h.container.read(executionControllerProvider).userQuestions,
        isEmpty,
      );
    });

    test('重启恢复将挂起中的 ask_question 回收为中断失败并给出准确说明', () async {
      final h = await ToolLoopHarness.create();
      final run = await seedInterrupted(
        h,
        [ToolCallStatus.executing],
        toolName: 'ask_question',
        arguments: {
          'questions': [
            {'id': 'q1', 'question': '选择目标环境？'},
          ],
        },
        channel: ExecutionChannel.app,
      );
      final runs = await h.runs();
      await runs.awaitUser(run.id, 'record-0');

      final recovered = await runs.recover(afterRestart: true);
      final call = recovered.single.calls.single;
      expect(call.status, ToolCallStatus.failed);
      expect(call.result, contains('未收到回答'));
      expect(call.defaultPolicy, ToolPolicy.ask);
    });
  });
}
