import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/settings/default_permission_mode_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../skills/skill_test_support.dart' show sampleSkill;
import '../tools/tool_loop_harness.dart';
import '../workspace/local_process_driver.dart';

void main() {
  for (final mode in [PermissionMode.basic, PermissionMode.fullAccess]) {
    test('${mode.label} Skill 读取无需确认，复制按文件写入策略且不执行脚本', () async {
      final processes = LocalProcessDriver();
      addTearDown(processes.dispose);
      final h = await ToolLoopHarness.create(processes: processes);
      final workspaces = await h.container.read(
        workspaceRepositoryProvider.future,
      );
      await workspaces.saveEnvironment(
        RuntimeEnvironment(
          phase: EnvironmentPhase.ready,
          rootPath: workspaces.filesystem.layout.rootfs,
          revision: 'fixture',
        ),
      );
      final source = await Directory('${h.tempDir.path}/sample-skill').create();
      await File('${source.path}/SKILL.md').writeAsString(sampleSkill);
      final skills = await h.container.read(skillRepositoryProvider.future);
      final package = await skills.packages.prepare(
        source.path,
        zip: false,
        cancellation: RunCancellation(),
      );
      final skill = await skills.install(package, RunCancellation());
      await package.discard();
      final assistants = await h.container.read(
        assistantRepositoryProvider.future,
      );
      await assistants.save(
        (await assistants.ensureDefault()).copyWith(skillIds: {skill.id}),
      );
      await h.controller().setPermissionMode(mode);
      final confirmed = <String>[];
      h.onConfirmation = (request) async {
        confirmed.add(request.record.toolName);
        return ToolDecision.approved;
      };
      h.provider.turns.addAll([
        toolTurn(
          callId: 'read',
          toolName: 'read_skill',
          arguments: jsonEncode({'skillId': skill.id}),
        ),
        toolTurn(
          callId: 'copy',
          toolName: 'prepare_skill',
          arguments: jsonEncode({'skillId': skill.id}),
        ),
        textTurn('已准备'),
      ]);
      await h.controller().send('读取并复制 Skill');
      expect(
        confirmed,
        mode == PermissionMode.basic ? ['prepare_skill'] : isEmpty,
      );
      final records = await h.recordsByCall();
      expect(records['read']!.status, ToolCallStatus.succeeded);
      expect(records['copy']!.status, ToolCallStatus.succeeded);
      final copied = jsonDecode(records['copy']!.result!) as Map;
      expect(copied['executed'], isFalse);
      expect(processes.calls, isEmpty);
    });
  }

  test('空白模式是草稿；首发保存、切助手不改档、复制和新聊天独立', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final controller = h.controller();
    final conversations = await h.conversations();
    await controller.setPermissionMode(PermissionMode.fullAccess);
    expect(await conversations.watchConversations().first, isEmpty);
    expect(await h.database.select(h.database.workspaces).get(), isEmpty);
    final assistant = await controller.createAssistant(name: '另一个助手');
    await controller.selectAssistant(assistant.id);
    expect(
      h.container.read(conversationPermissionsProvider).value,
      const PermissionSelection(mode: PermissionMode.fullAccess),
    );
    h.provider.turns.add(textTurn('已执行'));
    await controller.send('测试');
    final first = h.conversationId()!;
    final saved = (await conversations.getThread(first))!.conversation;
    expect(saved.permissions.mode, PermissionMode.fullAccess);
    expect((await h.latestRun()).configuration.mode, PermissionMode.fullAccess);

    await controller.setPermissionMode(PermissionMode.basic);
    final copyId = await controller.duplicateFrom(first);
    await controller.setPermissionMode(PermissionMode.fullAccess);
    expect(
      (await conversations.getThread(first))!.conversation.permissions.mode,
      PermissionMode.basic,
    );
    expect(
      (await conversations.getThread(copyId))!.conversation.permissions.mode,
      PermissionMode.fullAccess,
    );
    await controller.openConversation(first);
    await h.waitUntil(
      () =>
          h.container.read(conversationPermissionsProvider).value?.mode ==
          PermissionMode.basic,
    );
    controller.startNewConversation();
    expect(
      h.container.read(conversationPermissionsProvider).value,
      const PermissionSelection(),
    );
    expect(await conversations.watchConversations().first, hasLength(2));
  });

  test('保存中不能发送或重复切换；切会话和改助手不会被迟到保存覆写', () async {
    final gate = Completer<void>();
    final entered = Completer<void>();
    final h = await ToolLoopHarness.create(
      beforePermissionSave: () async {
        entered.complete();
        await gate.future;
      },
    );
    final repository = await h.conversations();
    final a = await repository.createConversation();
    final b = await repository.createConversation();
    await h.controller().openConversation(a.id);
    final saving = h.controller().setPermissionMode(PermissionMode.fullAccess);
    await entered.future;
    expect(h.state().savingPermissionMode, isTrue);
    await expectLater(
      h.controller().send('不能按旧档发送'),
      throwsA(isA<OperationFailure>()),
    );
    await expectLater(
      h.controller().regenerate(),
      throwsA(isA<OperationFailure>()),
    );
    await expectLater(
      h.controller().setPermissionMode(PermissionMode.basic),
      throwsA(isA<OperationFailure>()),
    );
    final assistant = await h.controller().createAssistant(name: '并发选择');
    await h.controller().selectAssistant(assistant.id);
    await h.controller().openConversation(b.id);
    gate.complete();
    await saving;
    expect(h.conversationId(), b.id);
    expect(h.state().savingPermissionMode, isFalse);
    expect(
      (await repository.getThread(a.id))!.conversation.permissions.mode,
      PermissionMode.fullAccess,
    );
    expect(
      (await repository.getThread(a.id))!.conversation.assistantId,
      assistant.id,
    );
    expect(
      (await repository.getThread(b.id))!.conversation.permissions.mode,
      PermissionMode.basic,
    );
    expect(h.provider.requests, isEmpty);
  });

  test('模式保存失败保留原档，解除故障后可重试', () async {
    var fail = true;
    final h = await ToolLoopHarness.create(
      beforePermissionSave: () async {
        if (fail) throw const StorageFailure('保存权限模式失败');
      },
    );
    final repository = await h.conversations();
    final conversation = await repository.createConversation();
    await h.controller().openConversation(conversation.id);
    await expectLater(
      h.controller().setPermissionMode(PermissionMode.fullAccess),
      throwsA(isA<StorageFailure>()),
    );
    expect(
      (await repository.getThread(conversation.id))!.conversation.permissions,
      const PermissionSelection(),
    );
    expect(h.state().savingPermissionMode, isFalse);
    fail = false;
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    expect(
      (await repository.getThread(conversation.id))!.conversation.permissions,
      const PermissionSelection(mode: PermissionMode.fullAccess),
    );
  });

  test('运行中途从审批切到放行：自动通过挂起确认、后续直接执行并同步下轮上下文', () async {
    final write = RecordingTool(name: 'write_file', policy: ToolPolicy.ask);
    final h = await ToolLoopHarness.create(registry: ToolRegistry([write]));
    h.provider.turns.addAll([
      multiToolTurn([
        (callId: 'first', toolName: 'write_file', arguments: '{}'),
        (callId: 'second', toolName: 'write_file', arguments: '{}'),
      ]),
      textTurn('全部完成'),
    ]);

    final sending = h.controller().send('连续写入');
    await h.waitUntil(
      () => h.container.read(executionControllerProvider).confirmation != null,
    );
    expect(
      h.container
          .read(executionControllerProvider)
          .confirmation!
          .record
          .providerCallId,
      'first',
    );

    // 切到放行后，正在等待确认的 first 自动通过，second 也无需再询问。
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    await sending;

    expect(write.executions, hasLength(2));
    final records = await h.recordsByCall();
    expect(records['first']!.status, ToolCallStatus.succeeded);
    expect(records['second']!.status, ToolCallStatus.succeeded);
    expect(records['second']!.decision, isNull);
    expect(records['second']!.permission!.reason, contains('放行'));

    final run = await h.latestRun();
    expect(run.configuration.mode, PermissionMode.fullAccess);
    expect(h.provider.requests.length, greaterThanOrEqualTo(2));
    final initialContexts = h.provider.requests[0].messages
        .where((m) => m.role == ChatRole.system)
        .expand((m) => m.parts)
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .where((text) => text.contains('section="permissions"'))
        .toList();
    expect(initialContexts.last, contains('审批模式'));
    final nextContexts = h.provider.requests[1].messages
        .where((m) => m.role == ChatRole.system)
        .expand((m) => m.parts)
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .where((text) => text.contains('section="permissions"'))
        .toList();
    expect(nextContexts.last, contains('放行模式'));
  });

  test('运行中途从放行切到审批：下一个工具立即弹窗确认并同步下轮上下文', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    var count = 0;
    final write = RecordingTool(name: 'write_file', policy: ToolPolicy.ask)
      ..executeAsync = (arguments, cancellation) async {
        count++;
        if (count == 1) {
          started.complete();
          await gate.future;
        }
        return const ToolOutcome.success('ok');
      };
    final h = await ToolLoopHarness.create(registry: ToolRegistry([write]));
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    final confirmed = <String>[];
    h.onConfirmation = (request) async {
      confirmed.add(request.record.providerCallId!);
      return ToolDecision.approved;
    };
    h.provider.turns.addAll([
      multiToolTurn([
        (callId: 'first', toolName: 'write_file', arguments: '{}'),
        (callId: 'second', toolName: 'write_file', arguments: '{}'),
      ]),
      textTurn('已切回审批'),
    ]);

    final sending = h.controller().send('两步写入');
    await started.future;
    await h.controller().setPermissionMode(PermissionMode.basic);
    gate.complete();
    await sending;

    expect(confirmed, ['second']);
    expect(write.executions, hasLength(2));
    expect((await h.latestRun()).configuration.mode, PermissionMode.basic);
    expect(h.provider.requests.length, greaterThanOrEqualTo(2));
    final initialContexts = h.provider.requests[0].messages
        .where((m) => m.role == ChatRole.system)
        .expand((m) => m.parts)
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .where((text) => text.contains('section="permissions"'))
        .toList();
    expect(initialContexts.last, contains('放行模式'));
    final nextContexts = h.provider.requests[1].messages
        .where((m) => m.role == ChatRole.system)
        .expand((m) => m.parts)
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .where((text) => text.contains('section="permissions"'))
        .toList();
    expect(nextContexts.last, contains('审批模式'));
  });

  test('运行中途切到放行仍遵守显式每次确认规则，不绕过等待确认', () async {
    final write = RecordingTool(name: 'write_file', policy: ToolPolicy.ask);
    final h = await ToolLoopHarness.create(
      registry: ToolRegistry([write]),
      permissionRules: const [
        ToolPermissionRule(
          sourceKind: ToolSourceKind.builtIn,
          sourceId: 'builtIn',
          toolName: 'write_file',
          policy: ToolPolicy.ask,
        ),
      ],
    );
    h.provider.turns.addAll([
      toolTurn(callId: 'guarded', toolName: 'write_file', arguments: '{}'),
      textTurn('已拒绝'),
    ]);

    final sending = h.controller().send('受规则保护的写入');
    await h.waitUntil(
      () => h.container.read(executionControllerProvider).confirmation != null,
    );
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    final pending = h.container.read(executionControllerProvider).confirmation;
    expect(pending, isNotNull);
    expect(pending!.record.providerCallId, 'guarded');
    h.container
        .read(executionControllerProvider.notifier)
        .decide(pending.record.runId, pending.record.id, ToolDecision.rejected);
    await sending;
    expect(write.executions, isEmpty);
    expect(
      (await h.recordsByCall())['guarded']!.status,
      ToolCallStatus.rejected,
    );
  });

  test('A 运行中途切换模式不影响 B 与新聊天草稿，且持久化到 A 会话与运行', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final repository = await h.conversations();
    final b = await repository.createConversation();
    final output = StreamController<ChatChunk>();
    h.provider.turns.add(output.stream);
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    final sending = h.controller().send('保持运行');
    await h.waitUntil(() => h.provider.requests.isNotEmpty);
    final a = h.conversationId()!;

    await h.controller().setPermissionMode(PermissionMode.basic);
    await h.controller().openConversation(b.id);
    await h.waitUntil(
      () =>
          h.container.read(conversationPermissionsProvider).value?.mode ==
          PermissionMode.basic,
    );
    await h.controller().setPermissionMode(PermissionMode.fullAccess);
    h.controller().startNewConversation();
    h.controller().stopConversation(a);
    await sending;
    await output.close();

    expect(
      h.container.read(conversationPermissionsProvider).value,
      const PermissionSelection(),
    );
    expect(
      (await repository.getThread(a))!.conversation.permissions.mode,
      PermissionMode.basic,
    );
    expect(
      (await repository.getThread(b.id))!.conversation.permissions.mode,
      PermissionMode.fullAccess,
    );
    final runs = await h.database.select(h.database.agentRuns).get();
    expect(runs.single.configurationJson, contains('"mode":"basic"'));
  });

  test('设置默认权限后新开会话继承，草稿显式覆盖优先且不影响已有会话', () async {
    final askTool = RecordingTool(name: 'write_note', policy: ToolPolicy.ask);
    final h = await ToolLoopHarness.create(registry: ToolRegistry([askTool]));
    var confirmations = 0;
    h.onConfirmation = (_) async {
      confirmations++;
      return ToolDecision.approved;
    };

    // 空白草稿未手动切换前，修改设置中的默认权限会即时生效。
    expect(
      h.container.read(conversationPermissionsProvider).value!.mode,
      PermissionMode.basic,
    );
    await h.container
        .read(defaultPermissionModeControllerProvider.notifier)
        .setDefaultMode(PermissionMode.fullAccess);
    expect(
      h.container.read(conversationPermissionsProvider).value!.mode,
      PermissionMode.fullAccess,
    );

    // 首次发送创建的新会话直接采用默认「放行」模式，无需弹窗即可执行。
    h.provider.turns.addAll([
      toolTurn(callId: 'c1', toolName: 'write_note', arguments: '{}'),
      textTurn('已执行'),
    ]);
    await h.controller().send('写文件');
    // 等待异步标题生成消耗结束，避免抢占下一会话的预设响应。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final firstId = h.conversationId()!;
    expect(confirmations, 0);
    expect(askTool.executions, hasLength(1));
    expect(
      (await (await h.conversations()).getThread(firstId))!
          .conversation
          .permissions
          .mode,
      PermissionMode.fullAccess,
    );

    // 新开会话继续继承默认「放行」，但草稿中显式切为「审批」会覆盖默认项。
    h.controller().startNewConversation();
    expect(
      h.container.read(conversationPermissionsProvider).value!.mode,
      PermissionMode.fullAccess,
    );
    await h.controller().setPermissionMode(PermissionMode.basic);
    h.provider.turns.addAll([
      toolTurn(callId: 'c2', toolName: 'write_note', arguments: '{}'),
      textTurn('审批后执行'),
    ]);
    await h.controller().send('再次写入');
    final secondId = h.conversationId()!;
    expect(confirmations, 1);
    expect(
      (await (await h.conversations()).getThread(secondId))!
          .conversation
          .permissions
          .mode,
      PermissionMode.basic,
    );

    // 再把默认权限改回审批，不影响已落库的第一个放行会话。
    await h.container
        .read(defaultPermissionModeControllerProvider.notifier)
        .setDefaultMode(PermissionMode.basic);
    expect(
      (await (await h.conversations()).getThread(firstId))!
          .conversation
          .permissions
          .mode,
      PermissionMode.fullAccess,
    );
    h.controller().startNewConversation();
    expect(
      h.container.read(conversationPermissionsProvider).value!.mode,
      PermissionMode.basic,
    );
  });

  test('默认权限读取历史 plan 或非法值时安全回退审批模式', () async {
    SharedPreferences.setMockInitialValues({
      'default_permission_mode_v1': 'plan',
    });
    final storage = SettingsStorage(await SharedPreferences.getInstance());
    expect(storage.readDefaultPermissionMode(), PermissionMode.basic);

    await storage.writeDefaultPermissionMode(PermissionMode.fullAccess);
    expect(storage.readDefaultPermissionMode(), PermissionMode.fullAccess);
  });
}
