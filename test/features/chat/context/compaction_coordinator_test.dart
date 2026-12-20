import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/utils/token_estimator.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/tools/tool.dart';

import '../../tools/tool_loop_harness.dart';

void main() {
  late AppDatabase db;
  late AgentContextRepository summaries;
  late ModelRequestRepository requests;
  late ScriptedProvider provider;
  final profile = ProviderProfile(
    id: 'p',
    name: 'fixture',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://fixture.test',
    createdAt: DateTime(2026),
  );
  final messages = [
    const ResolvedMessage(
      sourceMessageId: 'old-user',
      role: ChatRole.user,
      parts: [ResolvedText('旧任务')],
    ),
    for (var i = 0; i < 6; i++)
      ResolvedMessage(
        sourceMessageId: 'a$i',
        role: ChatRole.assistant,
        parts: [ResolvedText('detail-$i ${'word ' * 4100}')],
      ),
    const ResolvedMessage(
      sourceMessageId: 'tail',
      role: ChatRole.user,
      parts: [ResolvedText('当前任务原文')],
    ),
  ];
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    summaries = AgentContextRepository(db);
    requests = ModelRequestRepository(db);
    provider = ScriptedProvider(ApiProtocol.openaiCompletions);
    await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            id: 'c',
            title: 'fixture',
            currentMessageId: const Value('tail'),
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
        );
  });
  tearDown(() => db.close());
  Future<void> build({Future<List<ResolvedMessage>> Function()? reload}) async {
    await CompactionCoordinator(summaries: summaries, requests: requests).build(
      conversationId: 'c',
      runId: 'r',
      branchHeadId: 'tail',
      profile: profile,
      provider: provider,
      request: ChatRequest(
        modelId: 'm',
        messages: messages,
        maxOutputTokens: 2048,
      ),
      cancellation: RunCancellation(),
      protectedIds: {'tail'},
      canReadHistory: true,
      contextWindow: 21000,
      reloadMessages: reload,
    );
  }

  test('分段压缩只在最终候选符合预算后激活，中间阶段组成累计父链', () async {
    provider.turns.addAll([textTurn('阶段一结论'), textTurn('阶段一与新增材料的累计结论')]);
    await build();
    expect(provider.requests, hasLength(2));
    final checkpoints = await summaries.list('c');
    expect(checkpoints, hasLength(2));
    expect(
      checkpoints.where((s) => s.adoption == SummaryAdoption.applied),
      hasLength(1),
    );
    expect(checkpoints.first.parentSummaryId, checkpoints.last.id);
    expect(
      checkpoints.first.afterTokens,
      lessThan(checkpoints.first.beforeTokens!),
    );
    expect(
      (await requests.list('c')).map((r) => r.summaryJobId).toSet(),
      hasLength(1),
    );
    expect(
      provider.requests.last.messages.single.parts
          .whereType<ResolvedText>()
          .single
          .text,
      contains('previousSummary'),
    );
  });

  test('第二阶段失败不激活第一阶段，付出的两个请求均保留', () async {
    provider.turns.addAll([
      textTurn('阶段一'),
      Stream.error(Exception('fixture')),
    ]);
    await expectLater(build(), throwsA(isA<OperationFailure>()));
    expect(provider.requests, hasLength(2));
    expect(
      (await summaries.list('c'))
          .where((s) => s.adoption == SummaryAdoption.applied),
      isEmpty,
    );
    expect(await requests.list('c'), hasLength(2));
  });

  test('激活事务重新核对来源；内容修订不采用旧结果', () async {
    provider.turns.addAll([textTurn('阶段一'), textTurn('累计结论')]);
    await expectLater(
      build(reload: () async => [messages.first, ...messages.skip(2)]),
      throwsA(isA<OperationFailure>()),
    );
    final checkpoints = await summaries.list('c');
    expect(checkpoints.first.adoption, SummaryAdoption.stale);
    expect(
      checkpoints.where((s) => s.adoption == SummaryAdoption.applied),
      isEmpty,
    );
  });

  test('采用写库失败不发布检查点，已收口请求消耗不回滚为免费', () async {
    provider.turns.addAll([textTurn('阶段一'), textTurn('累计结论')]);
    await db.customStatement(
      "CREATE TRIGGER reject_activation BEFORE UPDATE ON context_summaries WHEN json_extract(NEW.checkpoint_json, '\$.adoption') = 'applied' BEGIN SELECT RAISE(ABORT, 'fixture'); END",
    );
    await expectLater(build(), throwsA(isA<StorageFailure>()));
    expect(
      (await summaries.list('c'))
          .where((s) => s.adoption == SummaryAdoption.applied),
      isEmpty,
    );
    expect(await requests.list('c'), hasLength(2));
  });

  test('默认摘要关闭主会话高思考强度，且二分缩小前缀时 firstKeptMessageId 指向首个未压缩中间组', () async {
    provider.turns.addAll([textTurn('阶段一结论'), textTurn('累计结论')]);
    await CompactionCoordinator(summaries: summaries, requests: requests).build(
      conversationId: 'c',
      runId: 'r-effort',
      branchHeadId: 'tail',
      profile: profile,
      provider: provider,
      request: ChatRequest(
        modelId: 'm',
        messages: messages,
        maxOutputTokens: 2048,
        reasoningEffort: ReasoningEffort.high,
      ),
      cancellation: RunCancellation(),
      protectedIds: {'tail'},
      canReadHistory: true,
      contextWindow: 21000,
    );
    expect(provider.requests, hasLength(2));
    expect(
      provider.requests.every((r) => r.reasoningEffort == ReasoningEffort.off),
      isTrue,
    );
    final checkpoints = await summaries.list('c');
    // 第一阶段由二分裁剪了前缀，firstKeptMessageId 必须指向紧随 covered 之后的首个未压缩消息，而非跳到 tail。
    final firstStage = checkpoints.last;
    expect(firstStage.firstKeptMessageId, isNotNull);
    expect(firstStage.firstKeptMessageId, isNot('tail'));
    expect(
      firstStage.coveredMessageIds,
      isNot(contains(firstStage.firstKeptMessageId)),
    );
  });

  test('窄窗口末阶段有净收益且落入硬预算 inputBudget 时直接激活，避免反复判 tooLarge 空转', () async {
    String buildTextWithTokens(String unit, int targetTokens) {
      var repeats = 32;
      while (TokenEstimator.estimateText(unit * repeats) < targetTokens) {
        repeats += 32;
      }
      return unit * repeats;
    }

    // window=10000, output=2048, margin=1024 → inputBudget=6928, trigger(0.8)=5542。
    // 受保护尾段（含最后一条助手回复与当前用户消息）约 6000 tokens，旧历史约 2200 tokens：
    // 压缩前 ~8200 > inputBudget；压缩后 ~6100 落在 (5542, 6928] 且已无下一阶段可压，
    // 必须激活检查点而非反复判 tooLarge 丢弃。
    final tailText = buildTextWithTokens('alpha beta gamma delta ', 5900);
    final oldText = buildTextWithTokens('legacy context detail ', 2200);
    final narrowMessages = [
      const ResolvedMessage(
        sourceMessageId: 'old-u1',
        role: ChatRole.user,
        parts: [ResolvedText('旧上下文约束：目标系统采用灰度发布并保留双写回滚能力。')],
      ),
      ResolvedMessage(
        sourceMessageId: 'old-a1',
        role: ChatRole.assistant,
        parts: [ResolvedText(oldText)],
      ),
      const ResolvedMessage(
        sourceMessageId: 'recent-a2',
        role: ChatRole.assistant,
        parts: [ResolvedText('上一轮简要答复。')],
      ),
      ResolvedMessage(
        sourceMessageId: 'tail',
        role: ChatRole.user,
        parts: [ResolvedText(tailText)],
      ),
    ];
    provider.turns.add(textTurn('精简摘要：保留灰度发布与双写回滚约束。'));
    final built =
        await CompactionCoordinator(
          summaries: summaries,
          requests: requests,
        ).build(
          conversationId: 'c',
          runId: 'r-narrow',
          branchHeadId: 'tail',
          profile: profile,
          provider: provider,
          request: ChatRequest(
            modelId: 'm',
            messages: narrowMessages,
            maxOutputTokens: 2048,
          ),
          cancellation: RunCancellation(),
          protectedIds: {'tail'},
          canReadHistory: true,
          contextWindow: 10000,
        );
    expect(built.summaryId, isNotNull);
    expect(built.measurement!.estimatedInputTokens, lessThanOrEqualTo(6928));
    expect(built.measurement!.estimatedInputTokens, greaterThan(5542));
    final checkpoints = await summaries.list('c');
    expect(checkpoints, hasLength(1));
    expect(checkpoints.single.adoption, SummaryAdoption.applied);
  });
}
