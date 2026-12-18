import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/generated_ui_repository.dart';
import 'package:phase/features/generative_ui/engine/ui_branch_topology.dart';
import 'package:phase/features/generative_ui/engine/ui_history_projector.dart';
import 'package:phase/features/generative_ui/engine/ui_parser.dart';
import 'package:phase/features/generative_ui/engine/ui_state_perception.dart';
import 'package:phase/features/generative_ui/engine/ui_tool_data_resolver.dart';
import 'package:phase/features/generative_ui/engine/ui_version_migrator.dart';
import 'package:phase/features/generative_ui/models/ui_action.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';
import 'package:phase/features/generative_ui/state/ui_block_controller.dart';

void main() {
  const loanV1 = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算" revision="1">
  <state name="principal" type="number" initial="100" min="10" max="500" perceive="本金" unit="万"/>
  <state name="years" type="number" initial="30" min="5" max="30" perceive="年限" unit="年"/>
  <state name="legacy" type="string" initial="old"/>
  <Column gap="2">
    <Stat label="本金" value={principal} unit="万"/>
  </Column>
</phase-ui>''';

  const loanV2 = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算" revision="2" baseRevision="1">
  <state name="principal" type="number" initial="100" min="10" max="500" perceive="本金" unit="万"/>
  <state name="years" type="number" initial="20" min="5" max="20" perceive="年限" unit="年"/>
  <state name="prepay" type="number" initial="0" min="0" max="200" new="true" perceive="提前还款" unit="万"/>
  <Column gap="2">
    <Stat label="本金" value={principal} unit="万"/>
  </Column>
</phase-ui>''';

  group('UiVersionMigrator 跨轮次演进与状态迁移', () {
    test('canSupersede 校验同 id、递增 revision 与 baseRevision 匹配', () {
      final v1 = UiParser.parseDocument(loanV1);
      final v2 = UiParser.parseDocument(loanV2);
      expect(UiVersionMigrator.canSupersede(previous: v1, next: v2), isTrue);
      expect(UiVersionMigrator.canSupersede(previous: v2, next: v1), isFalse);

      final mismatchedBase = UiParser.parseDocument(
        loanV2.replaceFirst('baseRevision="1"', 'baseRevision="9"'),
      );
      expect(
        UiVersionMigrator.canSupersede(previous: v1, next: mismatchedBase),
        isFalse,
      );
    });

    test('migrate 保留兼容值、重置越界值、记录新增与移除字段', () {
      final v1 = UiParser.parseDocument(loanV1);
      final v2 = UiParser.parseDocument(loanV2);
      final migrated = UiVersionMigrator.migrate(
        previousDoc: v1,
        previousState: const {'principal': 180, 'years': 30, 'legacy': 'old'},
        nextDoc: v2,
      );

      expect(migrated.state['principal'], 180.0);
      expect(migrated.state['years'], 20.0); // 30 超出新版 max=20，重置为默认值 20
      expect(migrated.state['prepay'], 0.0);
      expect(migrated.summary.keptFields, contains('principal'));
      expect(migrated.summary.resetFields, contains('years'));
      expect(migrated.summary.addedFields, contains('prepay'));
      expect(migrated.summary.removedFields, contains('legacy'));
    });
  });

  group('UiBranchTopology 分支版本链识别', () {
    test('自动识别 v1 被 v2 取代并仅将最新 v2 纳入感知候选', () {
      final msg1 = ChatMessage(
        id: 'm1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p1',
            blockId: 'blk-1',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 1,
            rawSource: loanV1,
            summary: 'v1',
          ),
        ],
        createdAt: DateTime(2026, 12, 17, 10, 0),
      );
      final msg2 = ChatMessage(
        id: 'm2',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p2',
            blockId: 'blk-2',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 2,
            baseRevision: 1,
            rawSource: loanV2,
            summary: 'v2',
          ),
        ],
        createdAt: DateTime(2026, 12, 17, 10, 5),
      );

      final topology = UiBranchTopology.build(
        branchMessages: [msg1, msg2],
        stateRecords: const {},
      );

      final e1 = topology.entryForBlock('blk-1')!;
      final e2 = topology.entryForBlock('blk-2')!;
      expect(e1.isSuperseded, isTrue);
      expect(e1.supersededByBlockId, 'blk-2');
      expect(e1.supersededByRevision, 2);
      expect(e2.isSuperseded, isFalse);
      expect(e2.replacesBlockId, 'blk-1');
      expect(e2.versionChain, hasLength(2));
      expect(topology.perceptionCandidates, hasLength(1));
      expect(topology.perceptionCandidates.single.blockId, 'blk-2');
    });
  });

  group('UiStatePerceptionEngine 多界面感知与冻结', () {
    test('按相关性、手动覆盖、过期快照保护与预算整块裁剪生成 <host_observation>', () {
      final engine = UiStatePerceptionEngine();
      final docLoan = UiParser.parseDocument(loanV1);
      final docColor = UiParser.parseDocument('''
<phase-ui version="1" id="color" form="panel" title="配色调节">
  <state name="hue" type="number" initial="180" min="0" max="360" perceive="色相" unit="°"/>
  <Column gap="2"><Text value="ok"/></Column>
</phase-ui>''');

      final now = DateTime(2026, 12, 17, 12, 0);
      final candidates = [
        UiPerceptionCandidate(
          doc: docLoan,
          blockId: 'b-loan',
          messageId: 'm1',
          currentState: const {'principal': 240, 'years': 25},
          updatedAt: now.subtract(const Duration(minutes: 2)),
        ),
        UiPerceptionCandidate(
          doc: docColor,
          blockId: 'b-color',
          messageId: 'm2',
          currentState: const {'hue': 210},
          updatedAt: now.subtract(const Duration(minutes: 1)),
        ),
      ];

      // 1. 输入框提及「房贷试算」本金：命中贷款，不自动带入无关的配色
      final evaluated = engine.evaluate(
        candidates: candidates,
        draftText: '如果房贷试算的本金改到 240 万，月供多少？',
        now: now,
      );
      expect(evaluated[0].included, isTrue);
      expect(evaluated[1].included, isFalse);

      // 2. 冻结为 <host_observation>
      final frozen = engine.freeze(evaluated, now: now);
      expect(frozen.uiCount, 1);
      expect(frozen.fieldCount, greaterThanOrEqualTo(2));
      expect(frozen.observationText, contains('<host_observation'));
      expect(frozen.observationText, contains('100 万 → 240 万'));
      expect(frozen.observationText, contains('</host_observation>'));

      // 3. 超紧预算时整块裁掉低优先级界面，不截断字段
      final tight = engine.evaluate(
        candidates: candidates,
        draftText: '',
        manualOverrides: const {'loan': true, 'color': true},
        maxChars: 35,
        now: now,
      );
      expect(
        tight.any((b) => b.reason == UiPerceptionReason.budgetTrimmed),
        isTrue,
      );

      // 4. 快照过期（>= 24 小时）不自动选中，但允许手动附上
      final staleCandidate = UiPerceptionCandidate(
        doc: docLoan,
        blockId: 'b-stale',
        messageId: 'm3',
        currentState: const {'principal': 240},
        updatedAt: now,
        dataSnapshots: {
          'rows': UiDataSnapshot(
            name: 'rows',
            sourceId: 't1',
            toolName: 'read_file',
            sourceLabel: 'data.csv',
            capturedAt: now.subtract(const Duration(hours: 30)),
            recordCount: 5,
            data: const [],
          ),
        },
      );
      final staleEval = engine.evaluate(
        candidates: [staleCandidate],
        draftText: '本金',
        now: now,
      );
      expect(staleEval.single.included, isFalse);
      expect(staleEval.single.reason, UiPerceptionReason.staleSnapshot);

      final manualStale = engine.evaluate(
        candidates: [staleCandidate],
        draftText: '本金',
        manualOverrides: const {'loan': true},
        now: now,
      );
      expect(manualStale.single.included, isTrue);
    });

    test('evaluateUpdatesForSend 仅携带上次发送后新更新或手动引用的界面，历史旧改动与跨版本迁移不误触发', () {
      final engine = UiStatePerceptionEngine();
      final docLoan = UiParser.parseDocument(loanV1);
      final docColor = UiParser.parseDocument('''
<phase-ui version="1" id="color" form="panel" title="配色调节">
  <state name="hue" type="number" initial="180" min="0" max="360" perceive="色相" unit="°"/>
  <Column gap="2"><Text value="ok"/></Column>
</phase-ui>''');

      final lastSentAt = DateTime(2026, 12, 18, 12, 0);
      final candidates = [
        // 旧改动：在上次发送前改过，本次未动
        UiPerceptionCandidate(
          doc: docLoan,
          blockId: 'b-loan',
          messageId: 'm1',
          currentState: const {'principal': 240},
          updatedAt: lastSentAt.subtract(const Duration(minutes: 5)),
        ),
        // 新改动：在上次发送后改过
        UiPerceptionCandidate(
          doc: docColor,
          blockId: 'b-color',
          messageId: 'm2',
          currentState: const {'hue': 210},
          updatedAt: lastSentAt.add(const Duration(seconds: 20)),
        ),
      ];

      final updatesOnly = engine.evaluateUpdatesForSend(
        candidates: candidates,
        updatedAfter: lastSentAt,
        now: lastSentAt.add(const Duration(seconds: 30)),
      );
      expect(updatesOnly[0].included, isFalse);
      expect(updatesOnly[1].included, isTrue);
      expect(updatesOnly[1].reason, UiPerceptionReason.recent);

      // 已随本轮发送后（updatedAfter 推进到最新发送时间），两张卡都不再重复带出
      final afterSend = engine.evaluateUpdatesForSend(
        candidates: candidates,
        updatedAfter: lastSentAt.add(const Duration(seconds: 30)),
        now: lastSentAt.add(const Duration(minutes: 1)),
      );
      expect(afterSend.where((b) => b.included), isEmpty);

      // 手动引用旧卡片时优先纳入，即使预算吃紧也优先于自动更新保留
      final manualWins = engine.evaluateUpdatesForSend(
        candidates: candidates,
        updatedAfter: lastSentAt,
        manualOverrides: const {'loan': true},
        maxChars: 35,
        now: lastSentAt.add(const Duration(seconds: 30)),
      );
      expect(manualWins[0].included, isTrue);
      expect(manualWins[0].reason, UiPerceptionReason.manual);
      expect(manualWins[1].included, isFalse);
      expect(manualWins[1].reason, UiPerceptionReason.budgetTrimmed);

      // 助手升级 v1 -> v2 未被用户再编辑时，保留 v1 的旧 updatedAt，不伪装成本轮新改动
      final v1EditAt = DateTime(2026, 12, 18, 11, 50);
      final msg1 = ChatMessage(
        id: 'm-v1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p1',
            blockId: 'blk-v1',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 1,
            rawSource: loanV1,
            summary: 'v1',
          ),
        ],
        createdAt: DateTime(2026, 12, 18, 11, 45),
      );
      final msg2 = ChatMessage(
        id: 'm-v2',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p2',
            blockId: 'blk-v2',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 2,
            baseRevision: 1,
            rawSource: loanV2,
            summary: 'v2',
          ),
        ],
        createdAt: DateTime(2026, 12, 18, 12, 2),
      );
      final topo = UiBranchTopology.build(
        branchMessages: [msg1, msg2],
        stateRecords: {
          'blk-v1': GeneratedUiStateRecord(
            id: 'state-v1',
            blockId: 'blk-v1',
            conversationId: 'c1',
            branchScopeKey: '',
            messageId: 'm-v1',
            uiId: 'loan',
            revision: 1,
            values: const {'principal': 240},
            updatedAt: v1EditAt,
          ),
        },
      );
      expect(topo.perceptionCandidates.single.updatedAt, v1EditAt);
      final migratedEval = engine.evaluateUpdatesForSend(
        candidates: topo.perceptionCandidates,
        updatedAfter: lastSentAt,
        now: DateTime(2026, 12, 18, 12, 3),
      );
      expect(migratedEval.single.included, isFalse);
    });

    test('拖动滑块后立即触发发送（防抖 160ms 内）仍携带实时最新值，且延迟落库不伪造新时间戳', () async {
      final doc = UiParser.parseDocument(loanV1);
      final persisted = <GeneratedUiStateRecord>[];
      final live = <GeneratedUiStateRecord>[];
      final ctrl = UiBlockController(
        doc: doc,
        conversationId: 'c-slider',
        messageId: 'm-slider',
        branchScopeKey: '',
        blockId: 'blk-slider',
        onPersist: (r) async => persisted.add(r),
        onLiveStateChanged: live.add,
      );
      addTearDown(ctrl.dispose);

      // 模拟拖动滑块：尚在 160ms 防抖窗口内，persisted 为空，但 live 已同步拿到最新值
      ctrl.setField('principal', 260);
      expect(persisted, isEmpty);
      expect(live, hasLength(1));
      expect(live.single.values['principal'], 260);
      final editAt = live.single.updatedAt;

      // 模拟拖动后立刻点击直接发送选项触发 flushPendingPersist
      final flushed = ctrl.flushPendingPersist();
      expect(persisted, hasLength(1));
      expect(flushed.values['principal'], 260);
      expect(flushed.updatedAt, editAt);

      // 合并持久化与实时状态，并用评估器验证本次发送携带、发送后下一轮不重复携带
      final engine = UiStatePerceptionEngine();
      final candidate = UiPerceptionCandidate(
        doc: doc,
        blockId: 'blk-slider',
        messageId: 'm-slider',
        currentState: flushed.values,
        updatedAt: flushed.updatedAt,
      );
      final beforeSend = engine.evaluateUpdatesForSend(
        candidates: [candidate],
        updatedAfter: editAt.subtract(const Duration(seconds: 5)),
        now: editAt.add(const Duration(milliseconds: 5)),
      );
      expect(beforeSend.single.included, isTrue);
      final frozen = engine.freeze(
        beforeSend,
        now: editAt.add(const Duration(milliseconds: 5)),
      );
      expect(frozen.observationText, contains('260 万'));

      // 模拟再次拖动但在防抖落库前就点输入框发送：延迟落库后的 updatedAt 仍为真实编辑时间，不误触发下一轮
      ctrl.setField('principal', 300);
      final secondEditAt = live.last.updatedAt;
      final sentAt = secondEditAt.add(const Duration(milliseconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(persisted.last.values['principal'], 300);
      expect(persisted.last.updatedAt, secondEditAt);
      expect(persisted.last.updatedAt.isAfter(sentAt), isFalse);
    });
  });

  group('UiHistoryProjector 与 UiToolDataResolver', () {
    test('近期保留完整源码，较远历史投影为精简 JSON 并携带 sourceRef', () {
      const part = GeneratedUiPart(
        partId: 'p1',
        blockId: 'blk-old',
        uiId: 'loan',
        title: '房贷试算',
        form: 'card',
        revision: 2,
        rawSource: loanV2,
        summary: '房贷月供试算',
      );
      expect(
        UiHistoryProjector.projectPart(part, keepFullSource: true),
        loanV2,
      );

      final compact = jsonDecode(
        UiHistoryProjector.projectPart(part, keepFullSource: false),
      ) as Map<String, dynamic>;
      expect(compact['type'], 'generated_ui');
      expect(compact['id'], 'loan');
      expect(compact['revision'], 2);
      expect(compact['sourceRef'], 'blk-old');
    });

    test('UiToolDataResolver 解析当前分支成功工具 JSON/CSV，并拒绝缺失或失败工具', () {
      final doc = UiParser.parseDocument('''
<phase-ui version="1" id="sales" form="card" title="销售数据">
  <data name="rows" source="tool:tc-ok" field="rows"/>
  <data name="missing" source="tool:tc-other-branch"/>
  <data name="failed" source="tool:tc-fail"/>
  <Column gap="2"><Text value="ok"/></Column>
</phase-ui>''');

      final okRecord = ToolCallRecord(
        id: 'tc-ok',
        runId: 'r1',
        assistantMessageId: 'm1',
        toolName: 'read_file',
        arguments: const {'path': 'sales.json'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: jsonEncode({
          'text': jsonEncode({
            'rows': [
              {'month': '1 月', 'amount': 120},
              {'month': '2 月', 'amount': 180},
            ],
          }),
        }),
        createdAt: DateTime(2026, 12, 17, 9, 0),
        finishedAt: DateTime(2026, 12, 17, 9, 1),
      );
      final failedRecord = ToolCallRecord(
        id: 'tc-fail',
        runId: 'r1',
        assistantMessageId: 'm1',
        toolName: 'shell',
        arguments: const {'command': 'false'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.failed,
        result: 'exit 1',
        createdAt: DateTime(2026, 12, 17, 9, 0),
      );

      final snapshots = UiToolDataResolver.resolveAll(
        doc: doc,
        branchToolCalls: {'tc-ok': okRecord, 'tc-fail': failedRecord},
      );
      expect(snapshots['rows']!.error, isNull);
      expect(snapshots['rows']!.recordCount, 2);
      expect(snapshots['missing']!.error, isNotNull);
      expect(snapshots['failed']!.error, isNotNull);
    });
  });

  group('GeneratedUiRepository Drift v23 持久化与重启恢复', () {
    late AppDatabase db;
    late GeneratedUiRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = GeneratedUiRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('按 branchScopeKey 严格隔离并支持重启时收口进行中动作', () async {
      final now = DateTime(2026, 12, 17, 11, 0);
      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: 'conv-1',
              title: '测试会话',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'msg-1',
              conversationId: 'conv-1',
              role: ChatRole.assistant,
              status: MessageStatus.completed,
              createdAt: now,
            ),
          );
      final recordA = GeneratedUiStateRecord(
        id: GeneratedUiRepository.recordId(
          conversationId: 'conv-1',
          branchScopeKey: 'branch-a',
          blockId: 'blk-1',
        ),
        conversationId: 'conv-1',
        messageId: 'msg-1',
        branchScopeKey: 'branch-a',
        blockId: 'blk-1',
        uiId: 'loan',
        revision: 1,
        values: const {'principal': 150},
        actionStates: const {
          'install': UiToolActionState(
            actionId: 'install',
            toolName: 'install_packages',
            attempt: 1,
            phase: UiToolActionPhase.running,
            summary: '执行中',
          ),
        },
        updatedAt: now,
      );
      final recordB = GeneratedUiStateRecord(
        id: GeneratedUiRepository.recordId(
          conversationId: 'conv-1',
          branchScopeKey: 'branch-b',
          blockId: 'blk-1',
        ),
        conversationId: 'conv-1',
        messageId: 'msg-1',
        branchScopeKey: 'branch-b',
        blockId: 'blk-1',
        uiId: 'loan',
        revision: 1,
        values: const {'principal': 300},
        updatedAt: now,
      );

      await repo.upsert(recordA);
      await repo.upsert(recordB);

      final loadedA = await repo.getByBlock(
        conversationId: 'conv-1',
        branchScopeKey: 'branch-a',
        blockId: 'blk-1',
      );
      final loadedB = await repo.getByBlock(
        conversationId: 'conv-1',
        branchScopeKey: 'branch-b',
        blockId: 'blk-1',
      );
      expect(loadedA!.values['principal'], 150);
      expect(loadedB!.values['principal'], 300);

      // 模拟重启恢复：收口未完成工具动作，防止重放
      final settled = await repo.settleInFlightActions('conv-1');
      expect(settled, 1);

      final afterRestart = await repo.getByBlock(
        conversationId: 'conv-1',
        branchScopeKey: 'branch-a',
        blockId: 'blk-1',
      );
      expect(
        afterRestart!.actionStates['install']!.phase,
        UiToolActionPhase.incomplete,
      );
    });
  });
}
