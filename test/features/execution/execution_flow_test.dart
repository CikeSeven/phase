import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/tools/tool.dart';

import '../../support/fake_channel_driver.dart';
import '../tools/tool_loop_harness.dart';
import '../workspace/local_process_driver.dart';

void main() {
  test('原生停止进入真实 Loop 取消与落库，工具结果保留且不启动下一轮', () async {
    final tool = RecordingTool(
      name: 'device_action',
      channel: ExecutionChannel.accessibility,
    );
    final entered = Completer<void>();
    tool.executeAsync = (_, cancellation) async {
      entered.complete();
      await cancellation.whenCancelled;
      return const ToolOutcome.cancelled('请求已停止');
    };
    final h = await ToolLoopHarness.create(registry: ToolRegistry([tool]));
    final driver = h.container.read(channelDriverProvider) as FakeChannelDriver;
    h.provider.turns.add(
      toolTurn(callId: 'provider-call', toolName: tool.name, arguments: '{}'),
    );
    final sending = h.controller().send('执行设备动作');
    await entered.future;
    final run = await h.latestRun();
    expect(driver.starts, [run.id]);
    expect(driver.deviceTasks, [true]);
    driver.eventsController.add(NativeStop(run.id));
    await sending;
    final record = (await h.recordsByCall())['provider-call']!;
    expect(record.channel, ExecutionChannel.accessibility);
    expect(record.status, ToolCallStatus.cancelled);
    expect(record.id, isNot('provider-call'));
    expect(driver.ends, [run.id]);
    expect(h.provider.requests, hasLength(1));
    expect(h.state().isGenerating, isFalse);
    expect(h.container.read(executionControllerProvider).runId, isNull);
  });

  test('启动服务失败回填给 AI、不执行工具，后续模型轮与发送仍可用', () async {
    final tool = RecordingTool(
      name: 'device_action',
      channel: ExecutionChannel.accessibility,
    );
    final h = await ToolLoopHarness.create(registry: ToolRegistry([tool]));
    final driver = h.container.read(channelDriverProvider) as FakeChannelDriver;
    driver.startFailure = const ExecutionFailure(
      ExecutionFailureCode.permissionRequired,
    );
    h.provider.turns.addAll([
      toolTurn(callId: 'provider-call', toolName: tool.name, arguments: '{}'),
      textTurn('设备权限不可用，我可以继续提供文字帮助'),
    ]);
    await h.controller().send('执行设备动作');
    expect(tool.executions, isEmpty);
    final record = (await h.recordsByCall())['provider-call']!;
    expect(record.status, ToolCallStatus.failed);
    expect(record.errorCode, 'permissionRequired');
    expect(record.resultMessageId, isNotNull);
    expect(h.provider.requests, hasLength(2));
    expect((await h.latestRun()).finishReason, RunFinishReason.completed);
    expect(h.state().isGenerating, isFalse);
    h.provider.turns.add(textTurn('仅回答，不执行'));
    await h.controller().send('只回答');
    expect((await h.latestRun()).status, RunStatus.completed);
    expect(driver.starts, hasLength(1));
  });

  test('无效参数不启动服务；拒绝设备动作不会执行，任务结束释放已启动宿主', () async {
    final tool = RecordingTool(
      name: 'device_action',
      channel: ExecutionChannel.accessibility,
      policy: ToolPolicy.ask,
      schema: const {
        'type': 'object',
        'properties': {
          'node': {'type': 'string'},
        },
        'required': ['node'],
      },
    );
    final h = await ToolLoopHarness.create(registry: ToolRegistry([tool]));
    final driver = h.container.read(channelDriverProvider) as FakeChannelDriver;
    h.provider.turns.addAll([
      toolTurn(callId: 'bad', toolName: tool.name, arguments: '{}'),
      textTurn('参数不足，由 AI 处理错误'),
    ]);
    await h.controller().send('无效动作');
    expect(driver.starts, isEmpty);
    h.onConfirmation = (_) async => ToolDecision.rejected;
    h.provider.turns.addAll([
      toolTurn(
        callId: 'ask',
        toolName: tool.name,
        arguments: '{"node":"fixed"}',
      ),
      textTurn('已拒绝'),
    ]);
    await h.controller().send('需确认动作');
    expect(tool.executions, isEmpty);
    expect(driver.starts, hasLength(1));
    expect(driver.ends, driver.starts);
    expect((await h.recordsByCall())['ask']!.status, ToolCallStatus.rejected);
  });

  test('工作区 shell 与搜索工具在已授权无障碍或悬浮窗时也不挂载设备悬浮窗', () async {
    final rgBin = await _createRgFixtureBin();
    addTearDown(() async {
      if (await rgBin.exists()) await rgBin.delete(recursive: true);
    });
    final processes = LocalProcessDriver(
      environment: {'PATH': '${rgBin.path}:/usr/bin:/bin'},
    );
    addTearDown(processes.dispose);
    final (:harness, :driver) = await _prepareWorkspaceHarness(processes);
    harness.provider.turns.addAll([
      toolTurn(
        callId: 'shell-call',
        toolName: 'shell',
        arguments: jsonEncode({'command': 'printf ok'}),
      ),
      toolTurn(
        callId: 'find-call',
        toolName: 'find',
        arguments: jsonEncode({'pattern': '*.txt'}),
      ),
      toolTurn(
        callId: 'grep-call',
        toolName: 'grep',
        arguments: jsonEncode({'pattern': 'hello'}),
      ),
      textTurn('工作区命令和搜索都已完成'),
    ]);

    await harness.controller().send('查看工作区文件并运行命令');

    final records = await harness.recordsByCall();
    expect(records['shell-call']!.status, ToolCallStatus.succeeded);
    expect(records['find-call']!.status, ToolCallStatus.succeeded);
    expect(records['find-call']!.result, contains('note.txt'));
    expect(records['grep-call']!.status, ToolCallStatus.succeeded);
    expect(records['grep-call']!.result, contains('note.txt:1: hello phase'));
    final rgCalls = await File('${rgBin.path}/rg.calls').readAsLines();
    expect(rgCalls, hasLength(2));
    expect(rgCalls.first, contains('--files'));
    expect(rgCalls.last, contains('--json'));
    expect(processes.calls, hasLength(3));
    expect(processes.owners, isEmpty);
    expect(driver.deviceTasks.where((isDevice) => isDevice), isEmpty);
    expect(driver.starts, isEmpty);
    expect(harness.container.read(executionControllerProvider).runId, isNull);
    expect((await harness.latestRun()).status, RunStatus.completed);
  });

  test('缺少搜索依赖时 find 与 grep 如实失败且同样不挂载设备悬浮窗', () async {
    final emptyBin = await Directory.systemTemp.createTemp('phase_empty_bin_');
    addTearDown(() async {
      if (await emptyBin.exists()) await emptyBin.delete(recursive: true);
    });
    final processes = LocalProcessDriver(environment: {'PATH': emptyBin.path});
    addTearDown(processes.dispose);
    final (:harness, :driver) = await _prepareWorkspaceHarness(processes);
    harness.provider.turns.addAll([
      toolTurn(
        callId: 'find-call',
        toolName: 'find',
        arguments: jsonEncode({'pattern': '*.txt'}),
      ),
      toolTurn(
        callId: 'grep-call',
        toolName: 'grep',
        arguments: jsonEncode({'pattern': 'hello'}),
      ),
      textTurn('缺少搜索依赖'),
    ]);

    await harness.controller().send('搜索工作区文件');

    final records = await harness.recordsByCall();
    expect(records['find-call']!.status, ToolCallStatus.failed);
    expect(records['find-call']!.errorCode, 'searchDependencyMissing');
    expect(records['grep-call']!.status, ToolCallStatus.failed);
    expect(records['grep-call']!.errorCode, 'searchDependencyMissing');
    expect(processes.calls, hasLength(2));
    expect(processes.owners, isEmpty);
    expect(driver.deviceTasks.where((isDevice) => isDevice), isEmpty);
    expect(driver.starts, isEmpty);
    expect(harness.container.read(executionControllerProvider).runId, isNull);
    expect((await harness.latestRun()).status, RunStatus.completed);
  });
}

Future<({ToolLoopHarness harness, FakeChannelDriver driver})>
_prepareWorkspaceHarness(LocalProcessDriver processes) async {
  final harness = await ToolLoopHarness.create(processes: processes);
  final driver =
      harness.container.read(channelDriverProvider) as FakeChannelDriver;
  driver
    ..accessibilityConnected = true
    ..overlayAllowed = true;
  final repository = await harness.container.read(
    workspaceRepositoryProvider.future,
  );
  await repository.saveEnvironment(
    RuntimeEnvironment(
      phase: EnvironmentPhase.ready,
      rootPath: repository.filesystem.layout.rootfs,
      revision: 'fixture',
    ),
  );
  final assistants = await harness.container.read(
    assistantRepositoryProvider.future,
  );
  final assistant = await assistants.ensureDefault();
  final chats = await harness.container.read(
    conversationRepositoryProvider.future,
  );
  final chat = await chats.createConversation(assistantId: assistant.id);
  final workspace = (await repository.get(chat.workspaceId!))!;
  await File('${workspace.rootPath}/note.txt').writeAsString('hello phase\n');
  await harness.controller().openConversation(chat.id);
  harness.onConfirmation = (_) async => ToolDecision.approved;
  return (harness: harness, driver: driver);
}

/// 提供自包含的 `rg` 测试替身，避免测试隐式依赖宿主机 `/usr/bin/rg`（CI 镜像未预装 ripgrep）。
Future<Directory> _createRgFixtureBin() async {
  final bin = await Directory.systemTemp.createTemp('phase_rg_fixture_');
  await File('${bin.path}/rg.files')
      .writeAsBytes([...utf8.encode('note.txt'), 0]);
  await File('${bin.path}/rg.grep').writeAsString(
    '${jsonEncode({
      'type': 'match',
      'data': {
        'path': {'text': 'note.txt'},
        'lines': {'text': 'hello phase\n'},
        'line_number': 1,
      },
    })}\n',
  );
  final script = File('${bin.path}/rg');
  await script.writeAsString(
    '#!/bin/sh\n'
    '[ -f note.txt ] || exit 2\n'
    'printf "%s\\n" "\$*" >> "\$0.calls"\n'
    'for arg in "\$@"; do\n'
    '  if [ "\$arg" = "--files" ]; then\n'
    '    cat "\$0.files"\n'
    '    exit 0\n'
    '  fi\n'
    'done\n'
    'cat "\$0.grep"\n',
  );
  final chmod = await Process.run('chmod', ['+x', script.path]);
  if (chmod.exitCode != 0) {
    throw ProcessException(
      'chmod',
      ['+x', script.path],
      '${chmod.stderr}',
      chmod.exitCode,
    );
  }
  return bin;
}
