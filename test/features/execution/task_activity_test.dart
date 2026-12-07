import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/task_activity.dart';

TaskMessage message(
  String id,
  String text, {
  TaskPanelMessageKind kind = TaskPanelMessageKind.text,
}) => TaskMessage(
  id: id,
  kind: kind,
  label: kind == TaskPanelMessageKind.reasoning ? '思考' : '相月',
  text: text,
);

void main() {
  test('流式完成快照原位替换，前轮消息和工具保持实际顺序', () {
    var activity = const TaskActivity().replaceResponse('first', [
      message('first/r', '思考片段', kind: TaskPanelMessageKind.reasoning),
      message('first/t', '先读取文件'),
    ]);
    activity = activity.upsert(
      message('tool/read', 'notes.md', kind: TaskPanelMessageKind.tool),
    );
    activity = activity.replaceResponse('second', [message('second/t', '读到了')]);
    activity = activity.replaceResponse('second', [
      message('second/t', '读到了完整的正文'),
    ]);
    expect(activity.messages.map((m) => m.id), [
      'first/r',
      'first/t',
      'tool/read',
      'second/t',
    ]);
    expect(activity.messages.last.text, '读到了完整的正文');
    activity = activity.upsert(
      message('tool/read', '读取已完成', kind: TaskPanelMessageKind.tool),
    );
    expect(activity.messages.map((m) => m.id), [
      'first/r',
      'first/t',
      'tool/read',
      'second/t',
    ]);
  });

  test('最多携带最近六项，每项限长且不截断 UTF-16 代理对', () {
    var activity = const TaskActivity();
    for (var index = 0; index < 12; index++) {
      activity = activity.upsert(
        message('item/$index', '${'月' * 600}😀$index'),
      );
    }
    expect(activity.messages, hasLength(6));
    expect(activity.messages.first.id, 'item/6');
    expect(activity.messages.last.id, 'item/11');
    expect(activity.messages.every((m) => m.text.length <= 481), isTrue);
    expect(activity.messages.last.text, endsWith('😀11'));
    expect(
      () => activity.messages.add(message('more', '不应变更')),
      throwsUnsupportedError,
    );
  });

  test('开始后续模型请求保留工具结果文案与消息，不退回等待模型响应', () {
    final activity = const TaskActivity()
        .copyWith(status: '执行了读取文件', lastToolStatus: '执行了读取文件')
        .upsert(
          message('tool/read', 'notes.md', kind: TaskPanelMessageKind.tool),
        );
    final waiting = activity.waitForResponse();
    expect(waiting.phase, TaskPanelPhase.waitingModel);
    expect(waiting.status, '执行了读取文件');
    expect(waiting.messages.single.text, 'notes.md');
    expect(const TaskActivity().waitForResponse().status, '正在处理');
  });

  test('结构化步骤按稳定 ID 原位更新、累加总步数并有界截断', () {
    var activity = const TaskActivity(taskTitle: '  在示例商城\n搜索保温杯  ');
    for (var i = 0; i < 100; i++) {
      activity = activity.upsertStep(
        TaskStep(
          id: 'tool/$i',
          kind: TaskPanelStepKind.tool,
          label: '点击控件',
          toolName: 'click_node',
          detail: '条目 $i',
          status: TaskPanelStepStatus.succeeded,
          startedAtMs: i * 1000,
          durationMs: 500,
        ),
        countAsStep: true,
      );
    }
    expect(activity.stepCount, 100);
    expect(activity.steps, hasLength(TaskActivity.maxSteps));
    expect(activity.steps.first.id, 'tool/20');
    expect(activity.steps.last.id, 'tool/99');

    // 同 ID 更新不重复递增步数
    activity = activity.upsertStep(
      const TaskStep(
        id: 'tool/99',
        kind: TaskPanelStepKind.tool,
        label: '点击控件',
        toolName: 'click_node',
        detail: '已更新详情',
        status: TaskPanelStepStatus.failed,
      ),
      countAsStep: true,
    );
    expect(activity.stepCount, 100);
    expect(activity.steps.last.detail, '已更新详情');
    expect(activity.steps.last.status, TaskPanelStepStatus.failed);
    expect(panelSingleLine('  第一行\n  第二行  '), '第一行 第二行');
  });

  test('正文步骤保留换行并从头截取，其余步骤折叠为单行摘要', () {
    final longAnswer = '${'第一段\n' * 10}${'月' * TaskStep.maxTextLength}';
    final activity = const TaskActivity()
        .upsertStep(
          const TaskStep(
            id: 'text/m1/t0',
            kind: TaskPanelStepKind.text,
            label: '相月',
            detail: '先打开详情页\n- 再加入购物车',
          ),
        )
        .upsertStep(
          TaskStep(
            id: 'text/m2/t0',
            kind: TaskPanelStepKind.text,
            label: '相月',
            detail: longAnswer,
          ),
        )
        .upsertStep(
          const TaskStep(
            id: 'think/m1/r0',
            kind: TaskPanelStepKind.thinking,
            label: '已思考',
            detail: '第一行\n第二行',
          ),
        );
    expect(activity.steps[0].detail, '先打开详情页\n- 再加入购物车');
    final bounded = activity.steps[1].detail!;
    expect(bounded, startsWith('第一段\n第一段'));
    expect(bounded, endsWith('…'));
    expect(bounded.length, lessThanOrEqualTo(TaskStep.maxTextLength + 1));
    expect(activity.steps[2].detail, '第一行 第二行');
    // 正文片段不计入操作步数。
    expect(activity.stepCount, 0);
    expect(panelHead('短文本'), '短文本');
  });
}
