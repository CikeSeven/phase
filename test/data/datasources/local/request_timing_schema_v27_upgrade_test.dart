import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/generation_speed.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  test('schema 26 → 27 保数据升级新增 model_requests.timing_json 并保留旧请求记录', () async {
    final dir = Directory.systemTemp.createTempSync('phase_v27_upgrade_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/phase.sqlite';

    // 先建出完整库并写入一条旧请求，再手工回退到 v26 结构（移除 timing_json 列并将 user_version 置为 26）。
    var db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
    final workspaces = WorkspaceRepository(db, dir);
    final conversations = ConversationRepository(db, workspaces: workspaces);
    final requests = ModelRequestRepository(db);

    final conv = await conversations.createConversation(title: '历史测速迁移');
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-legacy',
        conversationId: conv.id,
        profileId: 'p1',
        protocol: ApiProtocol.openaiCompletions.name,
        requestedModelId: 'gpt-4o',
        createdAt: DateTime(2026, 12, 18, 20),
      ),
    );
    await requests.start('req-legacy');
    await requests.settle(
      'req-legacy',
      status: ModelRequestStatus.completed,
      usage: const TokenUsage(promptTokens: 20, outputTokens: 40),
      revision: 1,
      usageComplete: true,
    );
    await db.close();

    final rawDb = raw.sqlite3.open(path);
    try {
      rawDb.execute(sqliteKeyPragma(_hexKey));
      rawDb.execute('ALTER TABLE model_requests DROP COLUMN timing_json');
      rawDb.execute('PRAGMA user_version = 26');
    } finally {
      rawDb.close();
    }

    // 重新打开触发 26 → 27 迁移
    db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
    addTearDown(db.close);
    final upgradedRequests = ModelRequestRepository(db);

    final version = (await db.customSelect('PRAGMA user_version').getSingle())
        .read<int>('user_version');
    expect(version, db.schemaVersion);
    expect(db.schemaVersion, greaterThanOrEqualTo(27));

    // 旧记录保留且 timing 为 null
    final before = await upgradedRequests.list(conv.id);
    expect(before, hasLength(1));
    expect(before.single.id, 'req-legacy');
    expect(before.single.timing, isNull);
    expect(before.single.usage?.outputTokens, 40);

    // 新请求落库 timing_json 往返一致
    const timing = ModelRequestTiming(
      firstTokenLatencyMs: 520,
      decodeDurationMs: 2000,
      totalDurationMs: 2520,
      effectiveDurationMs: 2000,
      durationBasis: GenerationDurationBasis.decode,
      outputTokens: 150,
      reasoningTokens: 30,
      localOutputTokens: 148,
      tokenSource: OutputTokenSource.reported,
    );
    await upgradedRequests.prepare(
      ModelRequestRecord(
        id: 'req-v27',
        conversationId: conv.id,
        runId: 'run-v27',
        profileId: 'p1',
        protocol: ApiProtocol.anthropicMessages.name,
        requestedModelId: 'claude-sonnet',
        createdAt: DateTime(2026, 12, 18, 21),
      ),
    );
    await upgradedRequests.start('req-v27');
    await upgradedRequests.settle(
      'req-v27',
      status: ModelRequestStatus.completed,
      usage: const TokenUsage(promptTokens: 100, outputTokens: 150),
      revision: 1,
      usageComplete: true,
      timing: timing,
    );

    final after = await upgradedRequests.list(conv.id);
    final persisted = after.firstWhere((r) => r.id == 'req-v27');
    expect(persisted.timing, timing);
    expect(persisted.timing!.tokensPerSecond, closeTo(75.0, 0.01));
  });
}
