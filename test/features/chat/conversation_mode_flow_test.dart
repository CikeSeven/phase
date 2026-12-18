import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/context/builtin_behavior_templates.dart';
import 'package:phase/features/tools/tool.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test('新会话默认 Agent，项目会话默认 Agent，切换对话模式不改变权限模式', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final controller = h.controller();
    final conversations = await h.conversations();

    expect(
      h.container.read(conversationModeProvider).value,
      ConversationMode.agent,
    );
    expect(
      h.container.read(conversationPermissionsProvider).value?.mode,
      PermissionMode.basic,
    );

    h.provider.turns.add(textTurn('收到任务'));
    await controller.send('帮我排查问题');

    final convId = h.container.read(activeConversationProvider).conversationId!;
    final thread = await conversations.getThread(convId);
    expect(thread!.conversation.conversationMode, ConversationMode.agent);
    expect(thread.conversation.permissions.mode, PermissionMode.basic);
    expect(
      h.provider.requests.single.systemPrompt,
      contains(BuiltinBehaviorTemplates.agentModePrompt),
    );
    expect(
      h.provider.requests.single.systemPrompt,
      isNot(contains(BuiltinBehaviorTemplates.chatModePrompt)),
    );

    // 切换到 Chat 后不改变权限模式，下一轮运行切换为 Chat 提示词。
    final wasRunning = await controller.setConversationMode(
      ConversationMode.chat,
    );
    expect(wasRunning, isFalse);
    final updated = await conversations.getThread(convId);
    expect(updated!.conversation.conversationMode, ConversationMode.chat);
    expect(updated.conversation.permissions.mode, PermissionMode.basic);

    h.provider.turns.add(textTurn('你好呀'));
    await controller.send('嗨');
    expect(
      h.provider.requests.last.systemPrompt,
      contains(BuiltinBehaviorTemplates.chatModePrompt),
    );
    expect(
      h.provider.requests.last.systemPrompt,
      isNot(contains(BuiltinBehaviorTemplates.agentModePrompt)),
    );

    // 项目会话草稿默认 Agent。
    h.container
        .read(activeConversationProvider.notifier)
        .clear(projectId: 'proj-1');
    expect(
      h.container.read(conversationModeProvider).value,
      ConversationMode.agent,
    );
  });

  test('运行中切换模式不改动进行中运行快照，从下一次运行生效', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final controller = h.controller();
    final runs = await h.container.read(agentRunRepositoryProvider.future);

    final started = Completer<void>();
    final release = Completer<void>();
    h.provider.turns.add(
      (() async* {
        if (!started.isCompleted) started.complete();
        await release.future;
        yield const PartStart(partId: 'text_0', kind: PartKind.text);
        yield const TextDelta(partId: 'text_0', text: '第一轮完成');
        yield const PartEnd(
          partId: 'text_0',
          part: TextPart(text: '第一轮完成', partId: 'text_0'),
        );
        yield const ResponseEnd();
      })(),
    );

    final sendFuture = controller.send('先聊一句');
    await started.future;

    final runningNow = await controller.setConversationMode(
      ConversationMode.chat,
    );
    expect(runningNow, isTrue);

    release.complete();
    await sendFuture;

    final convId = h.container.read(activeConversationProvider).conversationId!;
    final firstRun = (await runs.listByConversation(convId)).first;
    expect(firstRun.configuration.conversationMode, ConversationMode.agent);

    h.provider.turns.add(textTurn('第二轮完成'));
    await controller.send('第二轮');
    final allRuns = await runs.listByConversation(convId);
    expect(allRuns, hasLength(2));
    final persistedFirst = allRuns.singleWhere((r) => r.id == firstRun.id);
    final secondRun = allRuns.singleWhere((r) => r.id != firstRun.id);
    expect(
      persistedFirst.configuration.conversationMode,
      ConversationMode.agent,
    );
    expect(secondRun.configuration.conversationMode, ConversationMode.chat);
  });
}
