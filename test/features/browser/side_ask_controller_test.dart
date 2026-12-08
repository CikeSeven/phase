import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/side_ask.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/side_ask_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/browser/workbench/side_ask/side_ask_controller.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';

class _FakeSecureKeyStorage implements SecureKeyStorage {
  final Map<String, String> _values = {'profile-1': 'sk-test-key'};

  @override
  Future<void> delete(String profileId) async => _values.remove(profileId);

  @override
  Future<void> deleteMcp(String credentialRef) async {}

  @override
  Future<void> deleteWebSearch(String providerId) async {}

  @override
  Future<String?> read(String profileId) async => _values[profileId];

  @override
  Future<String?> readMcp(String credentialRef) async => null;

  @override
  Future<String?> readWebSearch(String providerId) async => null;

  @override
  Future<void> write(String profileId, String apiKey) async =>
      _values[profileId] = apiKey;

  @override
  Future<void> writeMcp(String credentialRef, String value) async {}

  @override
  Future<void> writeWebSearch(String providerId, String apiKey) async {}
}

class _FakeAiProvider implements AiProvider {
  _FakeAiProvider(this.onStream);

  final Stream<ChatChunk> Function(ChatRequest request) onStream;
  final List<ChatRequest> capturedRequests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    capturedRequests.add(request);
    return onStream(request);
  }
}

ChatModelSelection _testSelection({bool requiresKey = true}) =>
    ChatModelSelection(
      profile: ProviderProfile(
        id: 'profile-1',
        name: 'Test Provider',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://example.invalid/v1',
        requiresKey: requiresKey,
        defaultModel: 'test-model',
        createdAt: DateTime(2026, 12, 8),
      ),
      model: 'test-model',
      supportsReasoning: true,
      supportsImages: false,
      supportsTools: false,
      effort: ReasoningEffort.low,
    );

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late ConversationRepository conversations;
  late SideAskRepository sideAsks;
  late _FakeSecureKeyStorage keyStorage;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tempDir = Directory.systemTemp.createTempSync('phase_side_ask_ctrl');
    conversations = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, tempDir),
    );
    sideAsks = SideAskRepository(db);
    keyStorage = _FakeSecureKeyStorage();
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ProviderContainer createContainer(_FakeAiProvider provider) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((_) async => db),
        conversationRepositoryProvider.overrideWith((_) async => conversations),
        sideAskRepositoryProvider.overrideWith((_) async => sideAsks),
        secureKeyStorageProvider.overrideWithValue(keyStorage),
        aiProviderFactoryProvider.overrideWithValue((_, _) => provider),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('首次侧问自动建线程、携带主对话只读节选、流式落盘且不写入主线消息表', () async {
    final conv = await conversations.createConversation(title: '宋词赏析');
    final now = DateTime(2026, 12, 8, 10, 0);
    final mainUser = await conversations.appendMessage(
      ChatMessage(
        id: 'main-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '请介绍苏轼的《定风波》')],
        createdAt: now,
      ),
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'main-a1',
        conversationId: conv.id,
        parentId: mainUser.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '《定风波·莫听穿林打叶声》作于黄州时期，体现豁达心境。')],
        createdAt: now.add(const Duration(seconds: 1)),
      ),
    );

    final provider = _FakeAiProvider((request) async* {
      yield const PartStart(partId: 'r1', kind: PartKind.reasoning);
      yield const ReasoningDelta(partId: 'r1', text: '先确认年代与典故');
      yield const PartStart(partId: 't1', kind: PartKind.text);
      yield const TextDelta(partId: 't1', text: '“一蓑烟雨任平生”出自');
      yield const TextDelta(partId: 't1', text: '元丰五年春的黄州沙湖道中。');
      yield const ResponseEnd(complete: true);
    });
    final container = createContainer(provider);
    final controller = container.read(sideAskControllerProvider.notifier);

    final created = await controller.sendMessage(
      conversationId: conv.id,
      text: '一蓑烟雨任平生是什么时候写的？',
      selection: _testSelection(),
      includeMainContext: true,
    );
    await controller.waitForIdle(created.id);

    // 1. 请求系统提示词包含主对话只读节选，且不下发工具定义
    expect(provider.capturedRequests, hasLength(1));
    final req = provider.capturedRequests.single;
    expect(req.tools, isEmpty);
    expect(req.systemPrompt, contains('请介绍苏轼的《定风波》'));
    expect(req.systemPrompt, contains('体现豁达心境'));

    // 2. 侧问线程与消息正确持久化，主对话消息数量丝毫不变
    final mainThread = await conversations.getThread(conv.id);
    expect(mainThread!.messages, hasLength(2));

    final persistedThreads = await sideAsks.listThreads(conv.id);
    expect(persistedThreads, hasLength(1));
    expect(persistedThreads.single.id, created.id);
    expect(persistedThreads.single.lastPreview, contains('元丰五年春'));

    final msgs = await sideAsks.getMessages(created.id);
    expect(msgs, hasLength(2));
    expect(msgs[0].role, SideAskRole.user);
    expect(msgs[1].role, SideAskRole.assistant);
    expect(msgs[1].status, SideAskMessageStatus.completed);
    expect(msgs[1].content, '“一蓑烟雨任平生”出自元丰五年春的黄州沙湖道中。');
    expect(msgs[1].reasoning, '先确认年代与典故');

    // 3. 关闭「附带主对话」继续追问时，仅携带侧问历史，不携带主对话节选
    await controller.sendMessage(
      conversationId: conv.id,
      threadId: created.id,
      text: '再给一句类似的词',
      selection: _testSelection(),
      includeMainContext: false,
    );
    await controller.waitForIdle(created.id);
    expect(provider.capturedRequests, hasLength(2));
    final secondReq = provider.capturedRequests.last;
    expect(secondReq.systemPrompt, isNot(contains('请介绍苏轼的《定风波》')));
    expect(secondReq.messages, hasLength(3));
  });

  test('流式中断停止立即生效并保留已输出片段，不会死锁', () async {
    final conv = await conversations.createConversation(title: '中断测试');
    final streamController = StreamController<ChatChunk>();
    addTearDown(streamController.close);

    final provider = _FakeAiProvider((_) => streamController.stream);
    final container = createContainer(provider);
    final controller = container.read(sideAskControllerProvider.notifier);

    final thread = await controller.sendMessage(
      conversationId: conv.id,
      text: '长回答测试',
      selection: _testSelection(),
      includeMainContext: false,
    );

    // 等待监听挂载并推入一段增量
    await Future<void>.delayed(const Duration(milliseconds: 20));
    streamController.add(const PartStart(partId: 't1', kind: PartKind.text));
    streamController.add(const TextDelta(partId: 't1', text: '已经生成的前半段'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.isStreaming(thread.id), isTrue);
    await controller.stop(thread.id);
    expect(controller.isStreaming(thread.id), isFalse);

    final msgs = await sideAsks.getMessages(thread.id);
    expect(msgs.last.status, SideAskMessageStatus.cancelled);
    expect(msgs.last.content, '已经生成的前半段');
  });

  test('流内错误记录失败态，retryLast 原位重试不重复插入用户消息', () async {
    final conv = await conversations.createConversation(title: '重试测试');
    var attempt = 0;
    final provider = _FakeAiProvider((_) async* {
      attempt++;
      if (attempt == 1) {
        yield const ResponseError(
          error: ProviderError(ProviderErrorCategory.network, '连接超时'),
        );
      } else {
        yield const PartStart(partId: 't1', kind: PartKind.text);
        yield const TextDelta(partId: 't1', text: '重试成功回复');
        yield const ResponseEnd(complete: true);
      }
    });
    final container = createContainer(provider);
    final controller = container.read(sideAskControllerProvider.notifier);

    final thread = await controller.sendMessage(
      conversationId: conv.id,
      text: '会失败一次的问题',
      selection: _testSelection(),
      includeMainContext: false,
    );
    await controller.waitForIdle(thread.id);

    var msgs = await sideAsks.getMessages(thread.id);
    expect(msgs, hasLength(2));
    expect(msgs.last.status, SideAskMessageStatus.failed);
    expect(msgs.last.errorMessage, isNotEmpty);

    await controller.retryLast(
      threadId: thread.id,
      selection: _testSelection(),
    );
    await controller.waitForIdle(thread.id);

    msgs = await sideAsks.getMessages(thread.id);
    expect(msgs, hasLength(2));
    expect(msgs.last.status, SideAskMessageStatus.completed);
    expect(msgs.last.content, '重试成功回复');
  });

  test('缺少必需 API Key 时拒绝发送且不留下空侧问线程', () async {
    final conv = await conversations.createConversation(title: '密钥缺失测试');
    await keyStorage.delete('profile-1');
    final provider = _FakeAiProvider((_) => const Stream.empty());
    final container = createContainer(provider);
    final controller = container.read(sideAskControllerProvider.notifier);

    await expectLater(
      () => controller.sendMessage(
        conversationId: conv.id,
        text: '测试提问',
        selection: _testSelection(requiresKey: true),
      ),
      throwsA(isA<OperationFailure>()),
    );
    expect(await sideAsks.listThreads(conv.id), isEmpty);
  });
}
