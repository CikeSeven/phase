import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/composer_draft_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../../support/fake_secure_storage.dart';

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [false, true]) {
    test(
      'schema 25 → 26 加密迁移创建草稿表并回填历史会话模型选择，同时保留助手默认与显式覆盖且幂等 ($background)',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'phase_v26_upgrade_${background ? 'bg' : 'fg'}',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/phase.sqlite';

        var db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: false,
        );
        final workspaces = WorkspaceRepository(db, dir);
        final conversations = ConversationRepository(
          db,
          workspaces: workspaces,
        );
        final assistants = AssistantRepository(db);
        final profiles = ProviderProfileRepository(
          db,
          SecureKeyStorage(FakeSecureStorage()),
        );
        final now = DateTime(2026, 12, 10, 12);

        final profile = await profiles.createProfile(
          name: '主服务商',
          baseUrl: 'https://example.invalid/v1',
          protocol: ApiProtocol.openaiCompletions,
          defaultModel: 'model-a',
          models: const [
            ProfileModel(id: 'model-old', enabled: true),
            ProfileModel(
              id: 'model-latest',
              enabled: true,
              supportsReasoning: true,
            ),
            ProfileModel(id: 'model-explicit', enabled: true),
            ProfileModel(id: 'model-assistant', enabled: true),
          ],
        );
        await assistants.save(
          Assistant(
            id: 'a-no-default',
            name: '普通助手',
            systemPrompt: '',
            createdAt: now,
          ),
        );
        await assistants.save(
          Assistant(
            id: 'a-with-default',
            name: '默认模型助手',
            systemPrompt: '',
            defaultModelSelection: ModelSelection(
              profileId: profile.id,
              modelId: 'model-assistant',
            ),
            createdAt: now,
          ),
        );

        // 会话 A：无 selection_json、无助手默认模型，先后运行过 model-old 与 model-latest。
        final convA = await conversations.createConversation(
          title: '旧会话 A',
          assistantId: 'a-no-default',
        );
        // 会话 B：绑定了带默认模型的助手，升级后应继续保持 selection_json = null。
        final convB = await conversations.createConversation(
          title: '助手默认会话 B',
          assistantId: 'a-with-default',
        );
        // 会话 C：已有显式 selection_json，升级不得改写。
        final convC = await conversations.createConversation(
          title: '显式覆盖会话 C',
          assistantId: 'a-no-default',
          modelSelectionOverride: ModelSelection(
            profileId: profile.id,
            modelId: 'model-explicit',
            reasoningEffort: ReasoningEffort.low,
          ),
        );
        // 会话 D：运行记录指向已删除服务商，应安全跳过。
        final convD = await conversations.createConversation(
          title: '失效服务商会话 D',
          assistantId: 'a-no-default',
        );

        Future<void> insertRun({
          required String id,
          required String conversationId,
          required String profileId,
          required String modelId,
          required ReasoningEffort effort,
          required DateTime createdAt,
          double? temperature,
        }) async {
          await db
              .into(db.agentRuns)
              .insert(
                AgentRunsCompanion.insert(
                  id: id,
                  conversationId: conversationId,
                  inputMessageId: 'msg-$id',
                  configurationJson: jsonEncode({
                    'modelSelection': ModelSelection(
                      profileId: profileId,
                      modelId: modelId,
                      reasoningEffort: effort,
                      temperature: temperature,
                    ).toJson(),
                  }),
                  status: RunStatus.completed,
                  maxTurns: 8,
                  createdAt: createdAt,
                ),
              );
        }

        await insertRun(
          id: 'run-a-1',
          conversationId: convA.id,
          profileId: profile.id,
          modelId: 'model-old',
          effort: ReasoningEffort.off,
          createdAt: now,
        );
        await insertRun(
          id: 'run-a-2',
          conversationId: convA.id,
          profileId: profile.id,
          modelId: 'model-latest',
          effort: ReasoningEffort.high,
          temperature: 0.7,
          createdAt: now.add(const Duration(minutes: 5)),
        );
        await insertRun(
          id: 'run-b-1',
          conversationId: convB.id,
          profileId: profile.id,
          modelId: 'model-assistant',
          effort: ReasoningEffort.medium,
          createdAt: now,
        );
        await insertRun(
          id: 'run-c-1',
          conversationId: convC.id,
          profileId: profile.id,
          modelId: 'model-old',
          effort: ReasoningEffort.off,
          createdAt: now,
        );
        await insertRun(
          id: 'run-d-1',
          conversationId: convD.id,
          profileId: 'deleted-profile',
          modelId: 'ghost-model',
          effort: ReasoningEffort.off,
          createdAt: now,
        );
        await db.close();

        // 模拟真实 v25 库：移除 composer_drafts 并将 user_version 置回 25。
        final fixture = raw.sqlite3.open(path)
          ..execute(sqliteKeyPragma(_hexKey));
        try {
          fixture.execute('PRAGMA foreign_keys = OFF');
          fixture.execute('DROP TABLE IF EXISTS composer_drafts');
          fixture.execute('PRAGMA user_version = 25');
          fixture.execute('PRAGMA foreign_keys = ON');
        } finally {
          fixture.close();
        }

        for (var attempt = 0; attempt < 2; attempt++) {
          db = openAppDatabase(
            path: path,
            hexKey: _hexKey,
            background: background,
          );
          try {
            final upgradedConvs = ConversationRepository(
              db,
              workspaces: WorkspaceRepository(db, dir),
            );
            final drafts = ComposerDraftRepository(db);

            final threadA = await upgradedConvs.getThread(convA.id);
            final selectionA = threadA!.conversation.modelSelectionOverride;
            expect(selectionA, isNotNull);
            expect(selectionA!.profileId, profile.id);
            expect(selectionA.modelId, 'model-latest');
            expect(selectionA.reasoningEffort, ReasoningEffort.high);
            // 运行时采样参数不应固死到会话模型覆盖里。
            expect(selectionA.temperature, isNull);

            final threadB = await upgradedConvs.getThread(convB.id);
            expect(threadB!.conversation.modelSelectionOverride, isNull);

            final threadC = await upgradedConvs.getThread(convC.id);
            expect(
              threadC!.conversation.modelSelectionOverride,
              ModelSelection(
                profileId: profile.id,
                modelId: 'model-explicit',
                reasoningEffort: ReasoningEffort.low,
              ),
            );

            final threadD = await upgradedConvs.getThread(convD.id);
            expect(threadD!.conversation.modelSelectionOverride, isNull);

            if (attempt == 0) {
              await drafts.save('new', '123');
              await drafts.save(
                composerDraftScopeKeyFor(conversationId: convA.id),
                '234',
              );
            }
            final loaded = await drafts.loadAll();
            expect(loaded['new'], '123');
            expect(
              loaded[composerDraftScopeKeyFor(conversationId: convA.id)],
              '234',
            );

            final version =
                (await db.customSelect('PRAGMA user_version').getSingle())
                    .read<int>('user_version');
            expect(version, db.schemaVersion);
            expect(db.schemaVersion, greaterThanOrEqualTo(26));
            expect(
              await db.customSelect('PRAGMA foreign_key_check').get(),
              isEmpty,
            );
            expect(
              (await db.customSelect('PRAGMA quick_check').getSingle())
                  .data
                  .values
                  .single,
              'ok',
            );
          } finally {
            await db.close();
          }
        }
      },
    );
  }
}
