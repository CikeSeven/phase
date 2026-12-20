import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_selection.dart' as model;
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/conversation_title_generator.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

class _FakeAiProvider implements AiProvider {
  _FakeAiProvider(this.onStream);

  final Stream<ChatChunk> Function(ChatRequest request) onStream;
  final List<ChatRequest> requests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    requests.add(request);
    return onStream(request);
  }
}

List<ChatChunk> _textChunks(String text, {String partId = 'text_0'}) => [
  PartStart(partId: partId, kind: PartKind.text),
  TextDelta(partId: partId, text: text),
  PartEnd(
    partId: partId,
    part: TextPart(text: text, partId: partId),
  ),
  const ResponseEnd(),
];

void main() {
  const dbKey =
      'a1b2c3d4e5f60718293a4b5c6d7e8f90'
      'a1b2c3d4e5f60718293a4b5c6d7e8f90';

  late Directory tempDir;
  late AppDatabase db;
  late SecureKeyStorage keyStorage;
  late ConversationRepository conversations;
  late ModelRequestRepository requestRepo;
  late ProviderProfile profile;
  late ChatModelSelection selection;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('phase_title_gen');
    db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: dbKey,
    );
    keyStorage = SecureKeyStorage(FakeSecureStorage({'api_key_p1': 'sk-test'}));
    conversations = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, tempDir),
      attachments: AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
    );
    requestRepo = ModelRequestRepository(db);
    final profiles = ProviderProfileRepository(db, keyStorage);
    profile = await profiles.createProfile(
      name: '测试服务商',
      baseUrl: 'https://example.com/v1',
      protocol: ApiProtocol.openaiCompletions,
      models: const [
        ProfileModel(id: 'model-a', enabled: true, supportsReasoning: true),
      ],
      defaultModel: 'model-a',
    );
    selection = ChatModelSelection(
      profile: profile,
      model: 'model-a',
      supportsReasoning: true,
      supportsImages: true,
      supportsTools: true,
      effort: ReasoningEffort.off,
    );
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<(String, AgentRun)> seedFirstTurn({
    String userText = '请总结一下 Flutter Riverpod 3 迁移要点',
    String assistantText = 'Riverpod 3 引入了新的 Notifier API 与自动重试行为。',
  }) async {
    final now = DateTime.now();
    final conv = await conversations.createConversation();
    final user = await conversations.appendMessage(
      ChatMessage(
        id: 'user_1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: [TextPart(text: userText)],
        status: MessageStatus.completed,
        createdAt: now,
      ),
      updateTitle: true,
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'assistant_1',
        conversationId: conv.id,
        parentId: user.id,
        role: ChatRole.assistant,
        parts: [TextPart(text: assistantText)],
        status: MessageStatus.completed,
        createdAt: now.add(const Duration(seconds: 1)),
      ),
    );
    final run = AgentRun(
      id: 'run_1',
      conversationId: conv.id,
      inputMessageId: user.id,
      configuration: RunConfiguration(
        connection: RunConnection(
          profileId: profile.id,
          protocol: profile.protocol.name,
          baseUrl: profile.baseUrl,
          requiresKey: profile.requiresKey,
        ),
        modelSelection: model.ModelSelection(
          profileId: profile.id,
          modelId: 'model-a',
        ),
        systemPrompt: '',
      ),
      status: RunStatus.completed,
      createdAt: now,
    );
    return (conv.id, run);
  }

  test('首轮对话完成后生成标准化标题并记录请求', () async {
    final (conversationId, run) = await seedFirstTurn();
    final provider = _FakeAiProvider(
      (_) => Stream.fromIterable(_textChunks('标题： "Riverpod 3 迁移指南"\n多余解释')),
    );
    final generator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: keyStorage,
      buildProvider: (_, _) => provider,
    );

    await generator.generate(run: run, selection: selection);

    final thread = (await conversations.getThread(conversationId))!;
    expect(thread.conversation.title, 'Riverpod 3 迁移指南');

    final records = await requestRepo.list(conversationId);
    expect(records, hasLength(1));
    expect(records.single.purpose, ModelRequestPurpose.conversationTitle);
    expect(records.single.status, ModelRequestStatus.completed);
    expect(provider.requests, hasLength(1));
    expect(provider.requests.single.cacheScope, 'title:$conversationId');
  });

  test('目录声明不支持关闭思考的模型生成标题时自动使用最低支持档位并放宽输出预算', () async {
    final (conversationId, run) = await seedFirstTurn();
    final gptProfile = ProviderProfile(
      id: 'p-gpt',
      name: 'OpenAI',
      protocol: ApiProtocol.openaiResponses,
      baseUrl: 'https://api.openai.com/v1',
      presetId: 'openai',
      models: const [
        ProfileModel(id: 'gpt-5', enabled: true, supportsReasoning: true),
      ],
      defaultModel: 'gpt-5',
      createdAt: DateTime(2026),
    );
    const catalog = ModelCatalog(
      providers: {
        'openai': {
          'gpt-5': ModelCatalogEntry(
            reasoningEfforts: [
              ReasoningEffort.low,
              ReasoningEffort.medium,
              ReasoningEffort.high,
            ],
          ),
        },
      },
    );
    final gptSelection = describeChatModelSelection(
      profile: gptProfile,
      model: 'gpt-5',
      effort: ReasoningEffort.high,
      catalog: catalog,
    );
    final provider = _FakeAiProvider(
      (_) => Stream.fromIterable(_textChunks('Riverpod 3 迁移')),
    );
    final generator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: SecureKeyStorage(FakeSecureStorage({'api_key_p-gpt': 'sk-test'})),
      buildProvider: (_, _) => provider,
      loadModelCatalog: () async => catalog,
    );

    await generator.generate(run: run, selection: gptSelection);

    final thread = (await conversations.getThread(conversationId))!;
    expect(thread.conversation.title, 'Riverpod 3 迁移');
    expect(provider.requests, hasLength(1));
    expect(provider.requests.single.reasoningEffort, ReasoningEffort.low);
    expect(provider.requests.single.maxOutputTokens, 512);
  });

  test('用户已手动重命名时不被迟到自动标题覆写', () async {
    final (conversationId, run) = await seedFirstTurn();
    final started = Completer<void>();
    final streamController = StreamController<ChatChunk>();
    final provider = _FakeAiProvider((_) {
      started.complete();
      return streamController.stream;
    });
    final generator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: keyStorage,
      buildProvider: (_, _) => provider,
    );

    final pending = generator.generate(run: run, selection: selection);
    await started.future;

    await conversations.renameConversation(conversationId, '用户自定义标题');
    for (final chunk in _textChunks('迟到的自动标题')) {
      streamController.add(chunk);
    }
    await streamController.close();
    await pending;

    final thread = (await conversations.getThread(conversationId))!;
    expect(thread.conversation.title, '用户自定义标题');
  });

  test('调用前已取消或流进行中取消时停止生成且不改写标题', () async {
    final (conversationId, run) = await seedFirstTurn();
    final defaultTitle = (await conversations.getThread(conversationId))!
        .conversation
        .title;

    // 1) 调用前已取消：不发起模型请求。
    var providerCalls = 0;
    final preCancelled = RunCancellation()..cancel();
    final preGenerator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: keyStorage,
      buildProvider: (_, _) {
        providerCalls++;
        return _FakeAiProvider((_) => Stream.fromIterable(_textChunks('不应出现')));
      },
    );
    await preGenerator.generate(
      run: run,
      selection: selection,
      cancellation: preCancelled,
    );
    expect(providerCalls, 0);
    expect(await requestRepo.list(conversationId), isEmpty);

    // 2) 流进行中取消：请求落为 cancelled，标题保持默认。
    final streamStarted = Completer<void>();
    final streamCancelled = Completer<void>();
    final streamController = StreamController<ChatChunk>(
      onCancel: () {
        if (!streamCancelled.isCompleted) streamCancelled.complete();
      },
    );
    final midGenerator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: keyStorage,
      buildProvider: (_, _) => _FakeAiProvider((_) {
        streamStarted.complete();
        return streamController.stream;
      }),
    );
    final midCancellation = RunCancellation();
    final pending = midGenerator.generate(
      run: run,
      selection: selection,
      cancellation: midCancellation,
    );
    await streamStarted.future;
    midCancellation.cancel();
    await streamCancelled.future;
    await pending;

    final records = await requestRepo.list(conversationId);
    expect(records, hasLength(1));
    expect(records.single.status, ModelRequestStatus.cancelled);
    final thread = (await conversations.getThread(conversationId))!;
    expect(thread.conversation.title, defaultTitle);
  });

  test('模型请求抛错时记录失败且不影响已完成对话', () async {
    final (conversationId, run) = await seedFirstTurn();
    final defaultTitle = (await conversations.getThread(conversationId))!
        .conversation
        .title;
    final generator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requestRepo,
      keys: keyStorage,
      buildProvider: (_, _) => _FakeAiProvider(
        (_) => Stream<ChatChunk>.error(StateError('network')),
      ),
    );

    await expectLater(
      generator.generate(run: run, selection: selection),
      completes,
    );

    final records = await requestRepo.list(conversationId);
    expect(records, hasLength(1));
    expect(records.single.status, ModelRequestStatus.failed);
    expect(records.single.errorCode, 'titleGenerationFailed');
    final thread = (await conversations.getThread(conversationId))!;
    expect(thread.conversation.title, defaultTitle);
  });

  test('ChatController 首轮完成后触发自动标题，容器销毁时立即取消后台标题请求', () async {
    final preferences = await SharedPreferences.getInstance();
    var callIndex = 0;
    final titleStarted = Completer<void>();
    final titleStreamCancelled = Completer<void>();
    final titleStream = StreamController<ChatChunk>(
      onCancel: () {
        if (!titleStreamCancelled.isCompleted) {
          titleStreamCancelled.complete();
        }
      },
    );

    final provider = _FakeAiProvider((request) {
      callIndex++;
      if (callIndex == 1) {
        return Stream.fromIterable(_textChunks('第一轮主回复内容'));
      }
      if (!titleStarted.isCompleted) titleStarted.complete();
      return titleStream.stream;
    });

    final container = ProviderContainer(
      overrides: [
        modelRetryPolicyProvider.overrideWith(
          (ref) => const ModelRetryPolicy(maxRetries: 0),
        ),
        channelDriverProvider.overrideWith((ref) {
          final driver = FakeChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        commandChannelDriverProvider.overrideWith((ref) {
          final driver = FakeCommandChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
        sharedPreferencesProvider.overrideWithValue(preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWithValue(keyStorage),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(db, tempDir),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
        ),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (profile, apiKey) => provider,
        ),
      ],
    );

    final chatSub = container.listen(chatControllerProvider, (_, _) {});
    final modelSub = container.listen(modelSelectionProvider, (_, _) {});

    await container
        .read(chatControllerProvider.notifier)
        .send('介绍一下 Dart 3 模式匹配');
    await titleStarted.future.timeout(const Duration(seconds: 5));

    // 在后台标题生成挂起期间销毁容器，应取消标题请求且不抛异常。
    chatSub.close();
    modelSub.close();
    container.dispose();

    await expectLater(
      titleStreamCancelled.future.timeout(const Duration(seconds: 10)),
      completes,
    );
  });

  test('ChatController 首轮完成后后台标题正常落库', () async {
    final preferences = await SharedPreferences.getInstance();
    var callIndex = 0;
    final provider = _FakeAiProvider((request) {
      callIndex++;
      if (callIndex == 1) {
        return Stream.fromIterable(_textChunks('可以使用 switch 表达式进行模式匹配。'));
      }
      return Stream.fromIterable(_textChunks('Dart 3 模式匹配简介'));
    });

    final container = ProviderContainer(
      overrides: [
        modelRetryPolicyProvider.overrideWith(
          (ref) => const ModelRetryPolicy(maxRetries: 0),
        ),
        channelDriverProvider.overrideWith((ref) {
          final driver = FakeChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        commandChannelDriverProvider.overrideWith((ref) {
          final driver = FakeCommandChannelDriver();
          ref.onDispose(() => unawaited(driver.dispose()));
          return driver;
        }),
        modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
        sharedPreferencesProvider.overrideWithValue(preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWithValue(keyStorage),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(db, tempDir),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
        ),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (profile, apiKey) => provider,
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(container.listen(chatControllerProvider, (_, _) {}).close);
    addTearDown(container.listen(modelSelectionProvider, (_, _) {}).close);

    await container
        .read(chatControllerProvider.notifier)
        .send('介绍一下 Dart 3 模式匹配');

    final conversationId = container
        .read(activeConversationProvider)
        .conversationId!;
    var updated = false;
    for (var i = 0; i < 100 && !updated; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final thread = await conversations.getThread(conversationId);
      if (thread?.conversation.title == 'Dart 3 模式匹配简介') {
        updated = true;
      }
    }
    expect(updated, isTrue, reason: '首轮完成后应在后台写入自动生成的会话标题');
  });
}
