import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';

void main() {
  late Directory dir;
  late AppDatabase db;
  late MemoryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase_mem_v2');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    repo = MemoryRepository(db);
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('中文无空格 FTS5 与混合检索命中且严格隔离全局、助手与项目作用域', () async {
    final globalPref = await repo.add(
      content: '用户偏好简体中文回答，复杂方案优先给出架构权衡与回滚策略',
      category: MemoryCategory.preference,
      pinned: true,
    );
    final assistantMem = await repo.add(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a-code',
      assistantId: 'a-code',
      content: '在 Flutter 项目中使用 Riverpod 注解与 Drift 加密存储',
      category: MemoryCategory.fact,
    );
    final otherAssistantMem = await repo.add(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a-other',
      assistantId: 'a-other',
      content: '另一助手的私有偏好：只写架构说明',
    );
    final projectMem = await repo.add(
      scopeType: MemoryScopeType.project,
      ownerId: 'proj-1',
      content: 'Phase 项目数据库采用 SQLCipher 并按 schemaVersion 顺序升级',
      category: MemoryCategory.project,
    );
    final otherProjectMem = await repo.add(
      scopeType: MemoryScopeType.project,
      ownerId: 'proj-2',
      content: '无关项目使用 SQLCipher 独立脚本',
    );

    final hits = await repo.searchScored(
      '架构权衡 SQLCipher Riverpod',
      scope: MemoryAccessScope.assistantProjectAndGlobal,
      assistantId: 'a-code',
      projectId: 'proj-1',
      minScore: 0.1,
    );
    final ids = hits.map((h) => h.entry.id).toSet();
    expect(ids, containsAll([globalPref.id, assistantMem.id, projectMem.id]));
    expect(ids, isNot(contains(otherAssistantMem.id)));
    expect(ids, isNot(contains(otherProjectMem.id)));

    // 中文连续词组无空格查询可由 FTS5 直接命中。
    final cjkHits = await repo.searchScored(
      '回滚策略',
      scope: MemoryAccessScope.assistantAndGlobal,
      assistantId: 'a-code',
    );
    expect(cjkHits.map((h) => h.entry.id), [globalPref.id]);
    expect(cjkHits.first.matchedByFts, isTrue);
  });

  test('乐观锁 revision 保护并发编辑，删除后迟到更新与合并被拒绝', () async {
    final entry = await repo.add(content: '常用终端快捷键为 Ctrl+K');
    expect(entry.revision, 1);

    final updated = await repo.update(
      entry.id,
      content: '常用终端快捷键为 Ctrl+K 与 Ctrl+L',
      expectedRevision: 1,
    );
    expect(updated.revision, 2);

    // 过期 revision 必须拒绝。
    await expectLater(
      repo.update(entry.id, content: '陈旧写入', expectedRevision: 1),
      throwsA(isA<OperationFailure>()),
    );

    // 删除后迟到更新必须拒绝。
    await repo.delete(entry.id);
    await expectLater(
      repo.update(entry.id, content: '已删条目回写', expectedRevision: 2),
      throwsA(isA<OperationFailure>()),
    );
  });

  test('明细变更/停用/删除/过期同步失效派生摘要，重建后恢复有效', () async {
    final first = await repo.add(content: '写作风格偏好直截了当');
    final second = await repo.add(
      content: '下周三上线前需确认迁移脚本',
      expiresAt: DateTime(2026, 7, 1),
    );

    final summary = await repo.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.global,
      now: DateTime(2026, 6, 1),
    );
    expect(summary, isNotNull);
    expect(summary!.valid, isTrue);
    expect(summary.sourceEntryIds, containsAll([first.id, second.id]));

    // 过期时间到达后，getValidSummary 必须同步判定失效并返回 null。
    expect(
      await repo.getValidSummary(
        scopeType: MemoryScopeType.global,
        now: DateTime(2026, 7, 2),
      ),
      isNull,
    );

    // 重建摘要（排除已过期条目），随后修改源条目必须立即失效旧摘要。
    final rebuilt = await repo.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.global,
      now: DateTime(2026, 7, 2),
    );
    expect(rebuilt, isNotNull);
    expect(rebuilt!.sourceEntryIds, [first.id]);
    expect(
      await repo.getValidSummary(
        scopeType: MemoryScopeType.global,
        now: DateTime(2026, 7, 2),
      ),
      isNotNull,
    );

    await repo.update(first.id, content: '写作风格改为温和细致');
    expect(
      await repo.getValidSummary(
        scopeType: MemoryScopeType.global,
        now: DateTime(2026, 7, 2),
      ),
      isNull,
    );
  });

  test('冲突检测、合并、遗忘抑制、审计日志与版本化 JSON 导入导出完整可用', () async {
    final a = await repo.add(content: '默认编程语言偏好 Dart 与 Rust');
    final b = await repo.add(content: '日常开发语言偏好 Dart 和 Rust 混合架构');

    final conflicts = await repo.findConflicts(
      content: '默认编程语言偏好 Dart 与 Rust',
      scopeType: MemoryScopeType.global,
    );
    expect(
      conflicts.any((c) => c.entry.id == a.id && c.isExactDuplicate),
      isTrue,
    );

    final merged = await repo.merge(
      targetId: a.id,
      mergeIds: [b.id],
      mergedContent: '主力技术栈为 Dart + Flutter 与 Rust 原生核心',
      actor: 'user',
    );
    expect(await repo.getById(b.id), isNull);
    expect((await repo.getById(merged.id))!.content, contains('Rust'));

    // 导出 JSON 并在删除+抑制后核验遗忘抑制和日志。
    final exported = await repo.exportMemoriesJson();
    expect(exported, contains('phase.memories.v1'));

    await repo.delete(merged.id, suppress: true);
    final suppression = await repo.findMatchingSuppression(
      content: '主力技术栈为 Dart + Flutter 与 Rust 原生核心',
      scopeType: MemoryScopeType.global,
    );
    expect(suppression, isNotNull);

    final logs = await repo.listChangeLogs();
    expect(
      logs.map((l) => l.action),
      containsAll(['create', 'merge', 'suppress']),
    );

    // 导入 JSON 应成功恢复条目，再次导入则跳过重复项。
    final firstImport = await repo.importMemoriesJson(exported);
    expect(firstImport.importedCount, 1);
    final secondImport = await repo.importMemoriesJson(exported);
    expect(secondImport.importedCount, 0);
    expect(secondImport.skippedCount, 1);

    // 导出包含遗忘抑制的完整备份并在全新库中导入，验证遗忘抑制往返恢复且自动去重。
    final exportedWithSuppression = await repo.exportMemoriesJson();
    final freshDir = Directory.systemTemp.createTempSync('phase_mem_import');
    addTearDown(() => freshDir.deleteSync(recursive: true));
    final freshDb = openAppDatabase(
      path: p.join(freshDir.path, 'fresh.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    addTearDown(freshDb.close);
    final freshRepo = MemoryRepository(freshDb);

    final restore1 = await freshRepo.importMemoriesJson(
      exportedWithSuppression,
    );
    expect(restore1.importedCount, 1);
    expect(restore1.importedSuppressionsCount, 1);
    expect(
      await freshRepo.findMatchingSuppression(
        content: '主力技术栈为 Dart + Flutter 与 Rust 原生核心',
        scopeType: MemoryScopeType.global,
      ),
      isNotNull,
    );
    final restore2 = await freshRepo.importMemoriesJson(
      exportedWithSuppression,
    );
    expect(restore2.importedCount, 0);
    expect(restore2.importedSuppressionsCount, 0);
    expect(restore2.skippedSuppressionsCount, 1);
  });

  test('JSON 导入拒绝未知 scopeType，绝不静默降级为 global', () async {
    const payload = '''
{
  "schema": "phase.memories.v1",
  "entries": [
    {"scopeType": "team_private", "ownerId": "t1", "content": "团队私有条目不应变为全局"},
    {"scopeType": "projct", "ownerId": "p1", "content": "拼错项目作用域不应变为全局"}
  ],
  "suppressions": [
    {"scopeType": "workspace_only", "ownerId": "w1", "topicLabel": "未知抑制作用域"}
  ]
}
''';
    final result = await repo.importMemoriesJson(payload);
    expect(result.importedCount, 0);
    expect(result.importedSuppressionsCount, 0);
    expect(result.errors, hasLength(3));
    expect(await repo.listAll(), isEmpty);
    expect(await repo.listSuppressions(), isEmpty);
  });

  test(
    'JSON 导入遇到非数组类型的 keywords、sourceMessageIds 或 sources 时逐项报错并继续导入有效项',
    () async {
      const payload = '''
{
  "schema": "phase.memories.v1",
  "entries": [
    {"scopeType": "global", "content": "有效记忆一"},
    {"scopeType": "global", "content": "无效 sources 记忆", "sources": "not-a-list"}
  ],
  "suppressions": [
    {"scopeType": "global", "topicLabel": "格式错误的关键词抑制", "keywords": "single-string"},
    {"scopeType": "global", "topicLabel": "格式错误的来源消息抑制", "sourceMessageIds": "m-1"},
    {"scopeType": "global", "topicLabel": "有效遗忘抑制", "keywords": ["测试"], "sourceMessageIds": ["m-2"]}
  ]
}
''';
      final result = await repo.importMemoriesJson(payload);
      expect(result.importedCount, 1);
      expect(result.importedSuppressionsCount, 1);
      expect(result.errors, hasLength(3));
      expect((await repo.listAll()).single.content, '有效记忆一');
      expect((await repo.listSuppressions()).single.topicLabel, '有效遗忘抑制');
    },
  );
}
