import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/permission_mode.dart';

import 'dart:convert';

import 'package:phase/data/models/chat_request.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/features/tools/tool.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test('检索先限制助手/全局和启用范围；修改保留来源，删除不被迟到编辑复活', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final repository = MemoryRepository(h.database);
    final a = await repository.add(
      content: '茶 月相记录',
      assistantId: 'a',
      sourceMessageId: 'm',
      sourceRunId: 'r',
    );
    await repository.add(content: '茶 不同助手', assistantId: 'b');
    await repository.add(content: '茶 全局');
    expect(
      await repository.search(
        '茶',
        assistantId: 'a',
        scope: MemoryScope.disabled,
      ),
      isEmpty,
    );
    expect(
      (await repository.search(
        '茶',
        assistantId: 'a',
        scope: MemoryScope.assistant,
      )).map((e) => e.id),
      [a.id],
    );
    expect(
      await repository.search(
        '茶',
        assistantId: 'a',
        scope: MemoryScope.assistantAndGlobal,
      ),
      hasLength(2),
    );
    expect(
      await repository.search(
        '茶',
        assistantId: 'a',
        scope: MemoryScope.assistantAndGlobal,
        maxCharacters: 1,
      ),
      isEmpty,
    );
    await repository.update(a.id, content: '茶 改过', enabled: false);
    final updated = (await repository.watch().first).firstWhere(
      (e) => e.id == a.id,
    );
    expect(updated.sourceMessageId, 'm');
    expect(updated.sourceRunId, 'r');
    expect(
      await repository.search(
        '茶',
        assistantId: 'a',
        scope: MemoryScope.assistant,
      ),
      isEmpty,
    );
    await repository.delete(a.id);
    await expectLater(
      repository.update(a.id, content: '迟到内容', enabled: true),
      throwsA(isA<OperationFailure>()),
    );
    expect((await repository.watch().first).any((e) => e.id == a.id), isFalse);
  });

  test('默认「写入前确认」在审批模式下要求确认，放行模式下免确认直接写入，来源与检索完整', () async {
    for (final mode in PermissionMode.values) {
      final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      final assistants = await h.container.read(
        assistantRepositoryProvider.future,
      );
      final assistant = await assistants.ensureDefault();
      await assistants.save(
        assistant.copyWith(memoryScope: MemoryScope.assistant),
      );
      await h.controller().setPermissionMode(mode);
      h.provider.turns.addAll([
        toolTurn(
          callId: 'write',
          toolName: 'write_memory',
          arguments: '{"content":"偏好茶","scope":"assistant"}',
        ),
        toolTurn(
          callId: 'read',
          toolName: 'read_memory',
          arguments: '{"query":"茶"}',
        ),
        textTurn('完成'),
      ]);
      var asks = 0;
      h.onConfirmation = (_) async {
        asks++;
        return ToolDecision.approved;
      };
      await h.controller().send('记住我喜欢茶');
      expect(asks, mode == PermissionMode.fullAccess ? 0 : 1);
      final entries = await MemoryRepository(h.database).watch().first;
      expect(entries, hasLength(1));
      final run = await h.latestRun();
      expect(entries.single.sourceRunId, run.id);
      expect(entries.single.sourceMessageId, run.inputMessageId);
      expect((await h.recordsByCall())['read']!.result, contains('偏好茶'));
      expect(
        (await h.recordsByCall())['read']!.result,
        contains(run.inputMessageId),
      );
    }
  });

  test('放行模式下仍遵守「禁止模型写入」与显式工具询问规则', () async {
    // 1. 禁止模型写入在放行模式下仍严格拒绝
    final hDeny = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final personalization = await hDeny.container.read(
      personalizationRepositoryProvider.future,
    );
    await personalization.save(
      const GlobalPersonalizationSettings(memoryWriteApproval: ToolPolicy.deny),
    );
    final assistantsDeny = await hDeny.container.read(
      assistantRepositoryProvider.future,
    );
    final assistantDeny = await assistantsDeny.ensureDefault();
    await assistantsDeny.save(
      assistantDeny.copyWith(memoryScope: MemoryScope.assistant),
    );
    await hDeny.controller().setPermissionMode(PermissionMode.fullAccess);
    hDeny.provider.turns.addAll([
      toolTurn(
        callId: 'write',
        toolName: 'write_memory',
        arguments: '{"content":"禁止写入","scope":"assistant"}',
      ),
      textTurn('已拒绝'),
    ]);
    var denyAsks = 0;
    hDeny.onConfirmation = (_) async {
      denyAsks++;
      return ToolDecision.approved;
    };
    await hDeny.controller().send('记住这个');
    expect(denyAsks, 0);
    expect(await MemoryRepository(hDeny.database).watch().first, isEmpty);
    expect(
      (await hDeny.recordsByCall())['write']!.status,
      ToolCallStatus.rejected,
    );

    // 2. 显式工具权限规则（write_memory -> ask）在放行模式下仍生效
    final hRule = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final assistantsRule = await hRule.container.read(
      assistantRepositoryProvider.future,
    );
    final assistantRule = await assistantsRule.ensureDefault();
    await assistantsRule.save(
      assistantRule.copyWith(memoryScope: MemoryScope.assistant),
    );
    await hRule.controller().setPermissionMode(PermissionMode.fullAccess);
    await hRule.container
        .read(settingsStorageProvider)
        .writeToolPermissionRules(const [
          ToolPermissionRule(
            sourceKind: ToolSourceKind.builtIn,
            sourceId: 'builtIn',
            toolName: 'write_memory',
            policy: ToolPolicy.ask,
          ),
        ]);
    hRule.provider.turns.addAll([
      toolTurn(
        callId: 'write',
        toolName: 'write_memory',
        arguments: '{"content":"规则要求确认","scope":"assistant"}',
      ),
      textTurn('已确认'),
    ]);
    var ruleAsks = 0;
    hRule.onConfirmation = (_) async {
      ruleAsks++;
      return ToolDecision.approved;
    };
    await hRule.controller().send('记住这个规则');
    expect(ruleAsks, 1);
    expect(await MemoryRepository(hRule.database).watch().first, hasLength(1));
  });

  test('记忆写入审批设为自动允许时免确认直接写入', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final personalization = await h.container.read(
      personalizationRepositoryProvider.future,
    );
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
      ),
    );
    final assistants = await h.container.read(
      assistantRepositoryProvider.future,
    );
    final assistant = await assistants.ensureDefault();
    await assistants.save(
      assistant.copyWith(
        memoryScope: MemoryScope.assistant,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.assistantOnly,
          memoryWriteScope: MemoryAccessScope.assistantOnly,
          memoryWriteApproval: ToolPolicy.allow,
        ),
      ),
    );
    h.provider.turns.addAll([
      toolTurn(
        callId: 'write',
        toolName: 'write_memory',
        arguments: '{"content":"自动允许写入测试","scope":"assistant"}',
      ),
      textTurn('完成'),
    ]);
    var asks = 0;
    h.onConfirmation = (_) async {
      asks++;
      return ToolDecision.approved;
    };
    await h.controller().send('记住我喜欢自动允许');
    expect(asks, 0);
    final entries = await MemoryRepository(h.database).watch().first;
    expect(entries, hasLength(1));
  });

  test('中文记忆检索按条目预算，不被通用工具预览二次截断', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final assistants = await h.container.read(
      assistantRepositoryProvider.future,
    );
    final assistant = await assistants.ensureDefault();
    await assistants.save(
      assistant.copyWith(memoryScope: MemoryScope.assistant),
    );
    final repository = MemoryRepository(h.database);
    await repository.add(
      content: '${'月' * 1750}第一条末尾',
      assistantId: assistant.id,
    );
    await repository.add(
      content: '${'相' * 1750}第二条末尾',
      assistantId: assistant.id,
    );
    h.provider.turns.addAll([
      toolTurn(
        callId: 'read',
        toolName: 'read_memory',
        arguments: '{"query":""}',
      ),
      textTurn('已读取'),
    ]);
    await h.controller().send('读取我启用的记忆');
    final record = (await h.recordsByCall())['read']!;
    expect(utf8.encode(record.result!).length, greaterThan(8 * 1024));
    final replay = h.provider.requests.last.messages
        .expand((m) => m.parts)
        .whereType<ResolvedToolResult>()
        .single;
    expect(replay.content, record.result);
    expect(replay.content, contains('第一条末尾'));
    expect(replay.content, contains('第二条末尾'));
  });

  test('模型输出期间收紧作用域立即阻止全局写入，不因模型请求扩大范围', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final assistants = await h.container.read(
      assistantRepositoryProvider.future,
    );
    final assistant = await assistants.ensureDefault();
    await assistants.save(
      assistant.copyWith(memoryScope: MemoryScope.assistantAndGlobal),
    );
    Stream<ChatChunk> narrowedScope() async* {
      await assistants.save(
        assistant.copyWith(memoryScope: MemoryScope.assistant),
      );
      yield* toolTurn(
        callId: 'write',
        toolName: 'write_memory',
        arguments: '{"content":"全局偏好","scope":"global"}',
      );
    }

    h.onConfirmation = (_) async => ToolDecision.approved;
    h.provider.turns.addAll([narrowedScope(), textTurn('范围不足')]);
    await h.controller().send('保存记忆');
    expect(await MemoryRepository(h.database).watch().first, isEmpty);
    expect((await h.recordsByCall())['write']!.status, ToolCallStatus.failed);
  });
}
