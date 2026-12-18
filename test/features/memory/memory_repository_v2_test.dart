import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/memory_vector_codec.dart';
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
      locked: true,
      topic: '技术栈',
      actor: 'user',
    );
    expect(await repo.getById(b.id), isNull);
    expect((await repo.getById(merged.id))!.content, contains('Rust'));

    // 写入向量后导出 JSON，核验导出保留 locked/topic 且绝不包含撤销快照与向量字段。
    expect(
      await repo.updateEmbeddingIfFresh(
        id: merged.id,
        expectedRevision: merged.revision,
        expectedContentHash: merged.canonicalEmbeddingContentHash,
        vector: const [0.6, 0.8],
        modelKey: 'emb:export-check:d2',
      ),
      isTrue,
    );
    final exported = await repo.exportMemoriesJson();
    expect(exported, contains('phase.memories.v1'));
    final exportedMap = jsonDecode(exported) as Map<String, dynamic>;
    expect(exportedMap.containsKey('changeLogs'), isFalse);
    expect(exported, isNot(contains('beforeSnapshot')));
    expect(exported, isNot(contains('afterSnapshot')));
    expect(exported, isNot(contains('embeddingBlob')));
    expect(exported, isNot(contains('embeddingModelKey')));
    final exportedEntry =
        (exportedMap['entries'] as List).single as Map<String, dynamic>;
    expect(exportedEntry['locked'], isTrue);
    expect(exportedEntry['topic'], '技术栈');
    expect(exportedEntry.containsKey('embedding'), isFalse);
    expect(exportedEntry.containsKey('embeddingDim'), isFalse);
    expect(exportedEntry.containsKey('embeddingContentHash'), isFalse);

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

    // 默认导入必须遵守遗忘抑制契约：命中抑制的条目被跳过。
    final suppressedImport = await repo.importMemoriesJson(exported);
    expect(suppressedImport.importedCount, 0);
    expect(suppressedImport.skippedCount, 1);
    expect(suppressedImport.skippedSuppressedCount, 1);
    expect(await repo.listAll(), isEmpty);

    // 未命中抑制的新条目可正常导入并保留 locked/topic，且不自动标为人工确认。
    const nonSuppressedPayload = '''
{
  "schema": "phase.memories.v1",
  "entries": [
    {
      "scopeType": "global",
      "category": "preference",
      "content": "技术文档优先使用简体中文编写",
      "locked": true,
      "topic": "文档语言"
    }
  ]
}
''';
    final nonSuppressedImport = await repo.importMemoriesJson(
      nonSuppressedPayload,
    );
    expect(nonSuppressedImport.importedCount, 1);
    expect(nonSuppressedImport.skippedSuppressedCount, 0);
    final importedNonSuppressed = (await repo.listAll()).single;
    expect(importedNonSuppressed.locked, isTrue);
    expect(importedNonSuppressed.topic, '文档语言');
    expect(importedNonSuppressed.sourceType, MemorySourceType.imported);
    expect(importedNonSuppressed.isUserConfirmed, isFalse);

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
    expect(restore1.skippedSuppressedCount, 0);
    expect(restore1.importedSuppressionsCount, 1);
    final restoredFreshEntry = (await freshRepo.listAll()).single;
    expect(restoredFreshEntry.locked, isTrue);
    expect(restoredFreshEntry.topic, '文档语言');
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
    expect(restore2.skippedCount, 1);
    expect(restore2.importedSuppressionsCount, 0);
    expect(restore2.skippedSuppressionsCount, 1);

    // 显式移除遗忘抑制后，再次导入原备份应正常恢复条目并保留 locked/topic，重复导入则跳过。
    await repo.deleteSuppression(suppression!.id);
    final afterUnsuppress = await repo.importMemoriesJson(exported);
    expect(afterUnsuppress.importedCount, 1);
    expect(afterUnsuppress.skippedSuppressedCount, 0);
    final restoredTech = (await repo.listAll()).firstWhere(
      (e) => e.content == '主力技术栈为 Dart + Flutter 与 Rust 原生核心',
    );
    expect(restoredTech.locked, isTrue);
    expect(restoredTech.topic, '技术栈');
    expect(restoredTech.embedding, isNull);
    final duplicateImport = await repo.importMemoriesJson(exported);
    expect(duplicateImport.importedCount, 0);
    expect(duplicateImport.skippedCount, 1);
    expect(duplicateImport.skippedSuppressedCount, 0);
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

  test('确认语义：用户源自动确认、工具写入无确认不伪装、仅改元数据保留原确认、改正文重判并清除旧不明标记', () async {
    final userExplicit = await repo.add(
      content: '请称呼我为小林',
      sourceType: MemorySourceType.userExplicit,
      topic: '称呼',
    );
    expect(userExplicit.confirmedAt, isNotNull);
    expect(userExplicit.isUserConfirmed, isTrue);

    final userEdited = await repo.add(
      content: '默认代码注释使用简体中文',
      sourceType: MemorySourceType.userEdited,
    );
    expect(userEdited.confirmedAt, isNotNull);
    expect(userEdited.isUserConfirmed, isTrue);

    // 主会话工具写入（免审/放行场景）未显式传入 confirmedAt 时不标为人工确认。
    final toolUnconfirmed = await repo.add(
      content: '当前正在排查数据库迁移脚本',
      sourceType: MemorySourceType.modelExplicitTool,
      sourceMessageId: 'msg-tool-1',
      actor: 'mainModel',
    );
    expect(toolUnconfirmed.confirmedAt, isNull);
    expect(toolUnconfirmed.isUserConfirmed, isFalse);
    expect(toolUnconfirmed.isProtectedFromBackgroundOverwrite, isFalse);

    // 主会话工具经人工明确批准并传入 confirmedAt 时成为已确认事实。
    final approvedAt = DateTime(2026, 6, 10, 12, 0);
    final toolApproved = await repo.add(
      content: '架构评审默认展开权衡分析',
      sourceType: MemorySourceType.modelExplicitTool,
      sourceMessageId: 'msg-tool-2',
      confirmedAt: approvedAt,
      actor: 'mainModel',
    );
    expect(toolApproved.confirmedAt, approvedAt);
    expect(toolApproved.isUserConfirmed, isTrue);

    // 仅修改 pinned / locked 元数据必须保留原 confirmedAt。
    final pinnedOnly = await repo.update(
      toolApproved.id,
      pinned: true,
      locked: true,
    );
    expect(pinnedOnly.confirmedAt, approvedAt);
    expect(pinnedOnly.isUserConfirmed, isTrue);
    expect(pinnedOnly.pinned, isTrue);
    expect(pinnedOnly.locked, isTrue);

    // 模拟 v26 升级后带 legacyConfirmationUnknown 的旧工具写入记录：
    // 不计作人工确认，但后台仍保护；仅改 pinned/locked 保留原标记与原时间戳。
    final legacyTime = DateTime(2026, 1, 15, 8, 30);
    await (db.update(
      db.memoryEntries,
    )..where((t) => t.id.equals(toolUnconfirmed.id))).write(
      MemoryEntriesCompanion(
        confirmedAt: Value(legacyTime),
        legacyConfirmationUnknown: const Value(true),
      ),
    );
    final legacyEntry = (await repo.getById(toolUnconfirmed.id))!;
    expect(legacyEntry.legacyConfirmationUnknown, isTrue);
    expect(legacyEntry.isUserConfirmed, isFalse);
    expect(legacyEntry.isProtectedFromBackgroundOverwrite, isTrue);

    final legacyMetaUpdated = await repo.update(
      legacyEntry.id,
      pinned: true,
      locked: true,
    );
    expect(legacyMetaUpdated.legacyConfirmationUnknown, isTrue);
    expect(legacyMetaUpdated.confirmedAt, legacyTime);
    expect(legacyMetaUpdated.isUserConfirmed, isFalse);

    // 模型改写正文（未传 confirmedAt）时重判确认：清除 legacyConfirmationUnknown 且不沿用旧 confirmedAt。
    final modelRewritten = await repo.update(
      legacyMetaUpdated.id,
      content: '正在排查 SQLCipher 索引重建',
      actor: 'mainModel',
    );
    expect(modelRewritten.legacyConfirmationUnknown, isFalse);
    expect(modelRewritten.confirmedAt, isNull);
    expect(modelRewritten.isUserConfirmed, isFalse);

    // 再次置回 legacyConfirmationUnknown 后由用户手改正文：清除旧不明标记并写入新确认时间。
    await (db.update(
      db.memoryEntries,
    )..where((t) => t.id.equals(modelRewritten.id))).write(
      MemoryEntriesCompanion(
        confirmedAt: Value(legacyTime),
        legacyConfirmationUnknown: const Value(true),
      ),
    );
    final userRewritten = await repo.update(
      modelRewritten.id,
      content: 'SQLCipher 索引重建已确认方案',
      sourceType: MemorySourceType.userEdited,
      actor: 'user',
    );
    expect(userRewritten.legacyConfirmationUnknown, isFalse);
    expect(userRewritten.confirmedAt, isNotNull);
    expect(userRewritten.confirmedAt, isNot(legacyTime));
    expect(userRewritten.isUserConfirmed, isTrue);

    // 非人工合并产出新正文时同样不沿用旧确认时间。
    final secondary = await repo.add(
      content: '补充：迁移脚本需幂等',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final modelMerged = await repo.merge(
      targetId: toolApproved.id,
      mergeIds: [secondary.id],
      mergedContent: '架构评审展开权衡且迁移脚本保持幂等',
      actor: 'mainModel',
    );
    expect(modelMerged.confirmedAt, isNull);
    expect(modelMerged.isUserConfirmed, isFalse);
  });

  test('正文与主题变更清旧向量，updateEmbeddingIfFresh 条件写回拒绝陈旧结果且无业务副作用', () async {
    final modelKey = buildEmbeddingModelKey(
      profileId: 'p-emb',
      endpointFingerprint: computeEndpointFingerprint('https://emb.example/v1'),
      modelId: 'text-embedding-3-small',
      outputDimension: 3,
    );
    final entry = await repo.add(
      content: '偏好使用 Drift 加密数据库',
      topic: '存储栈',
      sourceType: MemorySourceType.userExplicit,
    );
    final summary = await repo.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.global,
    );
    expect(summary, isNotNull);
    final beforeEmbed = (await repo.getById(entry.id))!;
    final logsBefore = await repo.listChangeLogs(memoryId: entry.id);

    // 条件写回匹配当前版本与指纹：成功更新向量，但不改 revision/updatedAt/confirmedAt、不写日志、不失效摘要。
    final embedWriteAt = beforeEmbed.updatedAt.add(const Duration(minutes: 5));
    final written = await repo.updateEmbeddingIfFresh(
      id: entry.id,
      expectedRevision: beforeEmbed.revision,
      expectedContentHash: beforeEmbed.canonicalEmbeddingContentHash,
      vector: const [0.3, 0.4, 0.5],
      modelKey: modelKey,
      updatedAt: embedWriteAt,
    );
    expect(written, isTrue);
    final afterEmbed = (await repo.getById(entry.id))!;
    expect(afterEmbed.revision, beforeEmbed.revision);
    expect(afterEmbed.updatedAt, beforeEmbed.updatedAt);
    expect(afterEmbed.confirmedAt, beforeEmbed.confirmedAt);
    expect(afterEmbed.embeddingModelKey, modelKey);
    expect(afterEmbed.embeddingDim, 3);
    expect(
      afterEmbed.embeddingContentHash,
      beforeEmbed.canonicalEmbeddingContentHash,
    );
    expect(afterEmbed.embeddingUpdatedAt, embedWriteAt);
    expect(afterEmbed.hasValidEmbeddingFor(modelKey: modelKey, dim: 3), isTrue);
    expect(afterEmbed.embedding![0], closeTo(0.3, 1e-5));
    expect(afterEmbed.embedding![1], closeTo(0.4, 1e-5));
    expect(afterEmbed.embedding![2], closeTo(0.5, 1e-5));
    expect(
      (await repo.listChangeLogs(memoryId: entry.id)).length,
      logsBefore.length,
    );
    expect(
      await repo.getValidSummary(scopeType: MemoryScopeType.global),
      isNotNull,
    );

    // 版本不匹配、指纹不匹配或零向量/非有限向量均拒绝写回。
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: entry.revision + 1,
        expectedContentHash: entry.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0],
        modelKey: modelKey,
      ),
      isFalse,
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: entry.revision,
        expectedContentHash: computeMemoryEmbeddingContentHash(
          content: '不同正文',
          topic: '存储栈',
        ),
        vector: const [1.0, 0.0, 0.0],
        modelKey: modelKey,
      ),
      isFalse,
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: entry.revision,
        expectedContentHash: entry.canonicalEmbeddingContentHash,
        vector: const [0.0, 0.0, 0.0],
        modelKey: modelKey,
      ),
      isFalse,
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: entry.revision,
        expectedContentHash: entry.canonicalEmbeddingContentHash,
        vector: const [double.nan, 1.0, 0.0],
        modelKey: modelKey,
      ),
      isFalse,
    );

    // 正文变动立即清空旧向量，旧版本或旧指纹的迟到写回必须被拒绝。
    final oldRevision = entry.revision;
    final oldHash = entry.canonicalEmbeddingContentHash;
    final updated = await repo.update(
      entry.id,
      content: '偏好使用 Drift + SQLCipher 加密数据库',
    );
    expect(updated.embedding, isNull);
    expect(updated.embeddingModelKey, isNull);
    expect(updated.embeddingContentHash, isNull);
    expect((await repo.getById(entry.id))!.embedding, isNull);

    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: oldRevision,
        expectedContentHash: oldHash,
        vector: const [0.1, 0.2, 0.3],
        modelKey: modelKey,
      ),
      isFalse,
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: updated.revision,
        expectedContentHash: oldHash,
        vector: const [0.1, 0.2, 0.3],
        modelKey: modelKey,
      ),
      isFalse,
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: updated.revision,
        expectedContentHash: updated.canonicalEmbeddingContentHash,
        vector: const [0.7, 0.2, 0.1],
        modelKey: modelKey,
      ),
      isTrue,
    );

    // 仅修改主题（改变规范化向量输入）同样清旧向量；合并后也清旧向量。
    final topicUpdated = await repo.update(entry.id, topic: '数据库技术栈');
    expect(topicUpdated.embedding, isNull);
    expect(
      await repo.updateEmbeddingIfFresh(
        id: entry.id,
        expectedRevision: topicUpdated.revision,
        expectedContentHash: topicUpdated.canonicalEmbeddingContentHash,
        vector: const [0.2, 0.7, 0.1],
        modelKey: modelKey,
      ),
      isTrue,
    );
    final other = await repo.add(content: '数据库迁移需幂等可重试');
    final merged = await repo.merge(
      targetId: entry.id,
      mergeIds: [other.id],
      mergedContent: '使用 Drift + SQLCipher 且迁移保持幂等',
      actor: 'user',
    );
    expect(merged.embedding, isNull);
    expect((await repo.getById(merged.id))!.embedding, isNull);

    // 停用或已过期条目拒绝异步向量写回。
    final disabled = await repo.update(merged.id, enabled: false);
    expect(
      await repo.updateEmbeddingIfFresh(
        id: disabled.id,
        expectedRevision: disabled.revision,
        expectedContentHash: disabled.canonicalEmbeddingContentHash,
        vector: const [0.5, 0.5, 0.0],
        modelKey: modelKey,
      ),
      isFalse,
    );
    final expiring = await repo.add(
      content: '仅本周有效的临时提醒',
      expiresAt: DateTime(2026, 6, 1),
    );
    expect(
      await repo.updateEmbeddingIfFresh(
        id: expiring.id,
        expectedRevision: expiring.revision,
        expectedContentHash: expiring.canonicalEmbeddingContentHash,
        vector: const [0.5, 0.5, 0.0],
        modelKey: modelKey,
        now: DateTime(2026, 6, 2),
      ),
      isFalse,
    );
  });

  test('锁定保护阻断主项与次级 mergeIds 后台修改，applyAboutYouEdits 多来源原子仅改选中项', () async {
    final lockedPrimary = await repo.add(
      content: '架构评审必须列出回滚方案',
      topic: '评审规范',
      locked: true,
    );
    final unlockedPrimary = await repo.add(
      content: '日常问答保持简洁',
      topic: '回复风格',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final lockedSecondary = await repo.add(
      content: '禁止自动合并的锁定条件',
      topic: '回复风格',
      locked: true,
    );
    final unlockedSecondary = await repo.add(
      content: '可被合并的普通草稿',
      topic: '回复风格',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );

    // respectLock: true 阻断对锁定主项的 update/replace/delete/merge。
    await expectLater(
      repo.update(
        lockedPrimary.id,
        content: '尝试改写锁定主项',
        respectLock: true,
        actor: 'dreaming',
      ),
      throwsA(isA<OperationFailure>()),
    );
    await expectLater(
      repo.replace(
        lockedPrimary.id,
        content: '尝试替换锁定主项',
        expectedRevision: lockedPrimary.revision,
        respectLock: true,
        actor: 'dreaming',
      ),
      throwsA(isA<OperationFailure>()),
    );
    await expectLater(
      repo.delete(lockedPrimary.id, respectLock: true, actor: 'dreaming'),
      throwsA(isA<OperationFailure>()),
    );
    await expectLater(
      repo.merge(
        targetId: lockedPrimary.id,
        mergeIds: [unlockedSecondary.id],
        mergedContent: '尝试把次项并入锁定主项',
        respectLock: true,
        actor: 'dreaming',
      ),
      throwsA(isA<OperationFailure>()),
    );
    expect(await repo.getById(unlockedSecondary.id), isNotNull);

    // respectLock: true 阻断包含任意锁定次级项的 merge，且整笔事务回滚不误删其他普通次项。
    await expectLater(
      repo.merge(
        targetId: unlockedPrimary.id,
        mergeIds: [unlockedSecondary.id, lockedSecondary.id],
        mergedContent: '尝试通过次级合并绕过锁定',
        respectLock: true,
        actor: 'dreaming',
      ),
      throwsA(isA<OperationFailure>()),
    );
    expect((await repo.getById(unlockedPrimary.id))!.content, '日常问答保持简洁');
    expect(await repo.getById(unlockedSecondary.id), isNotNull);
    expect(await repo.getById(lockedSecondary.id), isNotNull);

    // 多来源「关于你」原子编辑：版本冲突整批拒绝；仅选中一条时未选项与无关作用域摘要均保持不变。
    final assistantEntry = await repo.add(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a-code',
      assistantId: 'a-code',
      content: '代码助手专注于架构与性能分析',
      topic: '职责',
    );
    final assistantSummaryBefore = (await repo.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a-code',
    ))!;
    await repo.saveSummary(
      scopeType: MemoryScopeType.global,
      content: '- [回复风格] 平时简短，评审详细',
      sourceEntries: [unlockedPrimary, lockedPrimary],
      structuredItems: [
        MemorySummaryItem(
          id: 'multi-1',
          topic: '回复风格',
          text: '平时简短，评审详细',
          sourceEntryIds: [unlockedPrimary.id, lockedPrimary.id],
          sourceRevisions: {
            unlockedPrimary.id: unlockedPrimary.revision,
            lockedPrimary.id: lockedPrimary.revision,
          },
        ),
      ],
    );

    // 任一选中项版本过期，整批原子拒绝，不会部分写入。
    await expectLater(
      repo.applyAboutYouEdits([
        AboutYouEntryEdit(
          memoryId: unlockedPrimary.id,
          expectedRevision: unlockedPrimary.revision,
          content: '不应被部分提交的内容',
        ),
        AboutYouEntryEdit(
          memoryId: lockedPrimary.id,
          expectedRevision: lockedPrimary.revision + 99,
          content: '版本冲突项',
        ),
      ]),
      throwsA(isA<OperationFailure>()),
    );
    expect((await repo.getById(unlockedPrimary.id))!.content, '日常问答保持简洁');

    // 多来源要点中仅勾选修改 unlockedPrimary：未选项 lockedPrimary 保持原状，且仅重建全局摘要。
    final editResult = await repo.applyAboutYouEdits([
      AboutYouEntryEdit(
        memoryId: unlockedPrimary.id,
        expectedRevision: unlockedPrimary.revision,
        content: '日常问答保持精炼，直接给结论',
        locked: true,
      ),
    ]);
    expect(editResult.batchId, isNotEmpty);
    expect(editResult.updatedEntries, hasLength(1));
    expect(editResult.deletedIds, isEmpty);
    expect(editResult.rebuiltScopeKeys, {
      memorySummaryScopeKey(MemoryScopeType.global, null),
    });

    final updatedSelected = (await repo.getById(unlockedPrimary.id))!;
    expect(updatedSelected.content, '日常问答保持精炼，直接给结论');
    expect(updatedSelected.locked, isTrue);
    expect(updatedSelected.sourceType, MemorySourceType.userEdited);
    expect(updatedSelected.isUserConfirmed, isTrue);
    expect(updatedSelected.revision, unlockedPrimary.revision + 1);

    final untouchedOther = (await repo.getById(lockedPrimary.id))!;
    expect(untouchedOther.content, lockedPrimary.content);
    expect(untouchedOther.revision, lockedPrimary.revision);

    final globalSummaryAfter = await repo.getValidSummary(
      scopeType: MemoryScopeType.global,
    );
    expect(globalSummaryAfter, isNotNull);
    expect(globalSummaryAfter!.content, contains('日常问答保持精炼，直接给结论'));
    expect(globalSummaryAfter.content, contains(lockedPrimary.content));

    final assistantSummaryAfter = (await repo.getValidSummary(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a-code',
    ))!;
    expect(assistantSummaryAfter.version, assistantSummaryBefore.version);
    expect(assistantSummaryAfter.sourceEntryIds, [assistantEntry.id]);
  });

  test('精准撤销恢复单次更新/删除/合并并分配递增版本，拒绝 ID 复用、合并后手改、重复与过期撤销', () async {
    // 1. 单次更新撤销：恢复正文并分配大于历史最大值的 revision，同时重建 FTS 并拒绝重复撤销。
    final upEntry = await repo.add(content: '最初偏好：快捷键使用 Vim 模式');
    final upOpId = 'op-update-1';
    final edited = await repo.update(
      upEntry.id,
      content: '误改偏好：快捷键使用 Emacs 模式',
      operationId: upOpId,
    );
    expect(edited.revision, 2);

    final undoUpdate = await repo.undoOperation(upOpId);
    expect(undoUpdate.undone, isTrue);
    expect(undoUpdate.restoredRevisionById[upEntry.id], 3);
    final restoredAfterUpdate = (await repo.getById(upEntry.id))!;
    expect(restoredAfterUpdate.content, '最初偏好：快捷键使用 Vim 模式');
    expect(restoredAfterUpdate.revision, 3);
    final ftsAfterUndo = await repo.searchScored(
      'Vim 模式',
      scope: MemoryAccessScope.assistantAndGlobal,
    );
    expect(ftsAfterUndo.map((h) => h.entry.id), contains(upEntry.id));

    // 重复撤销必须拒绝并给出原因。
    final dupUndo = await repo.undoOperation(upOpId);
    expect(dupUndo.undone, isFalse);
    expect(dupUndo.reason, isNotEmpty);

    // 2. 单次删除撤销：删除分配 newRevision = 3，撤销后恢复为 revision = 4 (> 3)。
    final delEntry = await repo.add(content: '删除测试初始内容');
    final delEdited = await repo.update(delEntry.id, content: '删除前最新版本内容');
    expect(delEdited.revision, 2);
    final delOpId = 'op-delete-1';
    await repo.delete(delEntry.id, operationId: delOpId);
    expect(await repo.getById(delEntry.id), isNull);

    final undoDelete = await repo.undoOperation(delOpId);
    expect(undoDelete.undone, isTrue);
    expect(undoDelete.restoredRevisionById[delEntry.id], 4);
    final restoredAfterDelete = (await repo.getById(delEntry.id))!;
    expect(restoredAfterDelete.content, '删除前最新版本内容');
    expect(restoredAfterDelete.revision, 4);

    // 3. 单次合并撤销：主次条目均恢复到合并前状态，且版本号均大于历史最大值。
    final mergeA = await repo.add(content: '合并前主条目 A');
    final mergeB = await repo.add(content: '合并前次条目 B');
    final mergeOpId = 'op-merge-1';
    await repo.merge(
      targetId: mergeA.id,
      mergeIds: [mergeB.id],
      mergedContent: '合并后的正文 AB',
      operationId: mergeOpId,
      actor: 'user',
    );
    expect(await repo.getById(mergeB.id), isNull);

    final undoMerge = await repo.undoOperation(mergeOpId);
    expect(undoMerge.undone, isTrue);
    expect(undoMerge.affectedMemoryIds, containsAll([mergeA.id, mergeB.id]));
    expect(undoMerge.restoredRevisionById[mergeA.id], 3);
    expect(undoMerge.restoredRevisionById[mergeB.id], 3);
    expect((await repo.getById(mergeA.id))!.content, '合并前主条目 A');
    expect((await repo.getById(mergeB.id))!.content, '合并前次条目 B');

    // 4. 删除后原 ID 被复用：拒绝回滚且不覆盖复用后的新条目。
    final reuseTarget = await repo.add(content: '即将被删除并复用 ID 的旧条目');
    const reuseDelOpId = 'op-delete-reused';
    await repo.delete(reuseTarget.id, operationId: reuseDelOpId);
    await db
        .into(db.memoryEntries)
        .insert(
          repo.entryCompanion(
            reuseTarget.copyWith(content: '复用相同 ID 的全新条目', revision: 1),
          ),
        );
    final reuseUndo = await repo.undoOperation(reuseDelOpId);
    expect(reuseUndo.undone, isFalse);
    expect(reuseUndo.reason, contains('ID'));
    expect((await repo.getById(reuseTarget.id))!.content, '复用相同 ID 的全新条目');

    // 5. 合并后主条目被后续手改：拒绝撤销合并，保留手改结果，不复活次级条目。
    final postMergeA = await repo.add(content: '二次合并主项');
    final postMergeB = await repo.add(content: '二次合并次项');
    const postMergeOpId = 'op-merge-edited-after';
    await repo.merge(
      targetId: postMergeA.id,
      mergeIds: [postMergeB.id],
      mergedContent: '二次合并结果',
      operationId: postMergeOpId,
      actor: 'user',
    );
    await repo.update(postMergeA.id, content: '用户后续手改后的最新正文');
    final mergeEditedUndo = await repo.undoOperation(postMergeOpId);
    expect(mergeEditedUndo.undone, isFalse);
    expect(mergeEditedUndo.reason, isNotEmpty);
    expect((await repo.getById(postMergeA.id))!.content, '用户后续手改后的最新正文');
    expect(await repo.getById(postMergeB.id), isNull);

    // 6. 撤销期限已过（undoExpiresAt）：拒绝回滚且条目维持现值。
    final expiringEntry = await repo.add(content: '过期撤销测试初始值');
    const expiredOpId = 'op-update-expired';
    final expiry = DateTime.now().add(const Duration(days: 1));
    await repo.update(
      expiringEntry.id,
      content: '过期撤销测试修改值',
      operationId: expiredOpId,
      undoExpiresAt: expiry,
    );
    final expiredUndo = await repo.undoOperation(
      expiredOpId,
      now: expiry.add(const Duration(seconds: 1)),
    );
    expect(expiredUndo.undone, isFalse);
    expect(expiredUndo.reason, contains('期限'));
    expect((await repo.getById(expiringEntry.id))!.content, '过期撤销测试修改值');
  });

  test(
    'undoBatch 部分成功、独占/共享抑制差异处理，以及遗忘与 purgeUndoSnapshots 彻底清除快照正文',
    () async {
      // 1. undoBatch：独立操作成功撤销，有后续手改的条目精准跳过并保留手改值。
      const batchId = 'batch-partial-undo';
      final createdInBatch = await repo.add(
        content: '批次内新增条目',
        batchId: batchId,
        operationId: 'op-batch-create',
        actor: 'dreaming',
        sourceType: MemorySourceType.consolidated,
      );
      final modifiedAfterBatch = await repo.add(content: '条目 B 初始值');
      await repo.update(
        modifiedAfterBatch.id,
        content: '条目 B 批次改写',
        batchId: batchId,
        operationId: 'op-batch-update-b',
        actor: 'dreaming',
      );
      // 用户在批次之后手动修改条目 B。
      await repo.update(modifiedAfterBatch.id, content: '条目 B 后续人工手改');

      final chainedInBatch = await repo.add(
        content: '条目 C 批次创建',
        batchId: batchId,
        operationId: 'op-batch-chain-1',
        actor: 'dreaming',
        sourceType: MemorySourceType.consolidated,
      );
      await repo.update(
        chainedInBatch.id,
        content: '条目 C 批次内二次修改',
        batchId: batchId,
        operationId: 'op-batch-chain-2',
        actor: 'dreaming',
      );

      final batchResult = await repo.undoBatch(batchId);
      expect(batchResult.allUndone, isFalse);
      expect(batchResult.undoneCount, 3);
      expect(batchResult.skippedCount, 1);
      expect(await repo.getById(createdInBatch.id), isNull);
      expect(await repo.getById(chainedInBatch.id), isNull);
      expect(
        (await repo.getById(modifiedAfterBatch.id))!.content,
        '条目 B 后续人工手改',
      );
      final skippedB = batchResult.results.singleWhere(
        (r) => r.operationId == 'op-batch-update-b',
      );
      expect(skippedB.undone, isFalse);
      expect(skippedB.reason, isNotEmpty);

      // 2. 独占遗忘抑制随撤销解除，共享或先前已存在的抑制必须保留。
      final exclusiveEntry = await repo.add(content: '仅由本次遗忘创建的独占抑制内容');
      const exclusiveOpId = 'op-suppress-exclusive';
      await repo.delete(
        exclusiveEntry.id,
        suppress: true,
        operationId: exclusiveOpId,
      );
      final exclusiveSup = await repo.findMatchingSuppression(
        content: '仅由本次遗忘创建的独占抑制内容',
        scopeType: MemoryScopeType.global,
      );
      expect(exclusiveSup, isNotNull);
      final undoExclusive = await repo.undoOperation(exclusiveOpId);
      expect(undoExclusive.undone, isTrue);
      expect(undoExclusive.removedSuppressionId, exclusiveSup!.id);
      expect(await repo.getById(exclusiveEntry.id), isNotNull);
      expect(
        await repo.findMatchingSuppression(
          content: '仅由本次遗忘创建的独占抑制内容',
          scopeType: MemoryScopeType.global,
        ),
        isNull,
      );

      // 共享抑制：两条同正文条目先后 suppress 共用同一抑制记录，撤销其中一条时保留抑制。
      final shared1 = await repo.add(content: '共享遗忘抑制主题内容');
      final shared2 = await repo.add(content: '共享遗忘抑制主题内容');
      const sharedOp1 = 'op-suppress-shared-1';
      const sharedOp2 = 'op-suppress-shared-2';
      await repo.delete(shared1.id, suppress: true, operationId: sharedOp1);
      await repo.delete(shared2.id, suppress: true, operationId: sharedOp2);
      final undoShared1 = await repo.undoOperation(sharedOp1);
      expect(undoShared1.undone, isTrue);
      expect(undoShared1.removedSuppressionId, isNull);
      expect(await repo.getById(shared1.id), isNotNull);
      expect(
        await repo.findMatchingSuppression(
          content: '共享遗忘抑制主题内容',
          scopeType: MemoryScopeType.global,
        ),
        isNotNull,
      );

      // 既有独立抑制：先手动建立抑制再 suppress 删除关联条目，撤销删除不移除既有抑制。
      await repo.addSuppression(
        scopeType: MemoryScopeType.global,
        content: '提前建立的独立抑制主题',
        topicLabel: '提前抑制',
      );
      final preSupEntry = await repo.add(content: '提前建立的独立抑制主题');
      const preSupOp = 'op-suppress-preexisting';
      await repo.delete(preSupEntry.id, suppress: true, operationId: preSupOp);
      final undoPreSup = await repo.undoOperation(preSupOp);
      expect(undoPreSup.undone, isTrue);
      expect(undoPreSup.removedSuppressionId, isNull);
      expect(
        await repo.findMatchingSuppression(
          content: '提前建立的独立抑制主题',
          scopeType: MemoryScopeType.global,
        ),
        isNotNull,
      );

      // 3. delete(suppress: true) 清除过往快照正文，purgeUndoSnapshots 彻底清除所有可恢复副本正文。
      final secretEntry = await repo.add(content: '敏感旧正文 alpha-999');
      await repo.update(secretEntry.id, content: '敏感修改正文 beta-888');
      const suppressSecretOp = 'op-suppress-secret';
      await repo.delete(
        secretEntry.id,
        suppress: true,
        suppressionTopic: '敏感主题',
        operationId: suppressSecretOp,
      );

      final logsAfterSuppress = await repo.listChangeLogs(
        memoryId: secretEntry.id,
      );
      final historicalLogs = logsAfterSuppress.where(
        (l) => l.action != 'suppress',
      );
      expect(historicalLogs, isNotEmpty);
      for (final log in historicalLogs) {
        expect(log.beforeSnapshot, isNull);
        expect(log.afterSnapshot, isNull);
        expect(log.summary, isNot(contains('alpha-999')));
        expect(log.summary, isNot(contains('beta-888')));
      }

      final purgedCount = await repo.purgeUndoSnapshots(
        memoryId: secretEntry.id,
      );
      expect(purgedCount, greaterThanOrEqualTo(1));

      final logsAfterPurge = await repo.listChangeLogs(
        memoryId: secretEntry.id,
      );
      for (final log in logsAfterPurge) {
        expect(log.beforeSnapshot, isNull);
        expect(log.afterSnapshot, isNull);
        expect(log.summary, isNot(contains('alpha-999')));
        expect(log.summary, isNot(contains('beta-888')));
      }
      expect(logsAfterPurge.any((l) => l.action == 'purge'), isTrue);

      // 彻底清除后不可再撤销恢复，同时仍保留最小化抑制指纹。
      final undoAfterPurge = await repo.undoOperation(suppressSecretOp);
      expect(undoAfterPurge.undone, isFalse);
      expect(undoAfterPurge.reason, isNotEmpty);
      expect(await repo.getById(secretEntry.id), isNull);
      expect(
        await repo.findMatchingSuppression(
          content: '敏感修改正文 beta-888',
          scopeType: MemoryScopeType.global,
        ),
        isNotNull,
      );

      // 到期清理：purgeUndoSnapshots(expiredOnly: true) 仅清理已到期快照，保留未到期快照。
      final baseNow = DateTime.now();
      final shortExpiry = baseNow.add(const Duration(days: 5));
      final longExpiry = baseNow.add(const Duration(days: 60));
      final purgeAt = baseNow.add(const Duration(days: 10));
      final shortEntry = await repo.add(
        content: '短期限快照条目',
        undoExpiresAt: shortExpiry,
      );
      final longEntry = await repo.add(
        content: '长期限快照条目',
        undoExpiresAt: longExpiry,
      );
      const shortOp = 'op-short-exp';
      const longOp = 'op-long-exp';
      await repo.update(
        shortEntry.id,
        content: '短期限修改值',
        operationId: shortOp,
        undoExpiresAt: shortExpiry,
      );
      await repo.update(
        longEntry.id,
        content: '长期限修改值',
        operationId: longOp,
        undoExpiresAt: longExpiry,
      );
      final expiredPurged = await repo.purgeUndoSnapshots(
        expiredOnly: true,
        now: purgeAt,
      );
      expect(expiredPurged, greaterThanOrEqualTo(1));
      final shortUndoAfterPurge = await repo.undoOperation(
        shortOp,
        now: baseNow.add(const Duration(days: 1)),
      );
      expect(shortUndoAfterPurge.undone, isFalse);
      expect(shortUndoAfterPurge.reason, contains('快照'));
      expect((await repo.undoOperation(longOp, now: purgeAt)).undone, isTrue);
    },
  );
}
