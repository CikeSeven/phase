import 'dart:async';
import 'dart:io';

import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

/// 记录读取次数、始终返回同一份凭证的密钥库。
class _Keys extends SecureKeyStorage {
  _Keys() : super(FakeSecureStorage({'api_key_test-profile': stored}));

  static const stored = 'retained-test-credential';
  var reads = 0;

  @override
  Future<String?> read(String providerProfileId) async {
    reads++;
    return stored;
  }
}

class _Provider implements AiProvider {
  _Provider(this.apiKey, this.onStream);

  final String apiKey;
  final void Function(String apiKey) onStream;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    onStream(apiKey);
    return Stream.fromIterable([
      const PartStart(partId: 'text_0', kind: PartKind.text),
      const TextDelta(partId: 'text_0', text: '回复'),
      const ResponseEnd(),
    ]);
  }
}

void main() {
  for (final requiresKey in [true, false]) {
    test('requiresKey=$requiresKey 决定是否读取并发送凭证', () async {
      final tempDir = Directory.systemTemp.createTempSync('phase_credentials');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = openAppDatabase(
        path: p.join(tempDir.path, 'phase.sqlite'),
        hexKey: '0123456789abcdef' * 4,
      );
      final keys = _Keys();
      await ProviderProfileRepository(db, keys).createProfile(
        name: '测试配置',
        baseUrl: 'https://example.invalid/v1',
        protocol: ApiProtocol.openaiCompletions,
        requiresKey: requiresKey,
        defaultModel: 'test-model',
        models: const [ProfileModel(id: 'test-model')],
      );
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      String? sentKey;
      final container = ProviderContainer(
        overrides: [
          conversationTitleGeneratorProvider.overrideWith((ref) async => null),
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
          sharedPreferencesProvider.overrideWith((ref) => preferences),
          appDatabaseProvider.overrideWith((ref) => db),
          secureKeyStorageProvider.overrideWith((ref) => keys),
          workspaceRepositoryProvider.overrideWith(
            (ref) => WorkspaceRepository(db, tempDir),
          ),
          attachmentStorageProvider.overrideWith(
            (ref) => AttachmentStorage(
              Directory(p.join(tempDir.path, 'attachments')),
            ),
          ),
          aiProviderFactoryProvider.overrideWith(
            (ref) =>
                (profile, key) => _Provider(key, (used) => sentKey = used),
          ),
        ],
      );
      final subscription = container.listen(chatControllerProvider, (_, _) {});
      final selectionSubscription = container.listen(
        modelSelectionProvider,
        (_, _) {},
      );
      try {
        await container.read(chatControllerProvider.notifier).send('你好');
        // 免 Key 配置不读取、也不发送任何旧凭据。
        expect(sentKey, requiresKey ? _Keys.stored : isEmpty);
        expect(keys.reads, requiresKey ? 1 : 0);
      } finally {
        selectionSubscription.close();
        subscription.close();
        container.dispose();
        await db.close();
      }
    });
  }

  test('多 API Key 遭遇限流或鉴权失败时自动切换到下一把可用密钥完成回答', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_key_failover');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
    );
    final rawStorage = FakeSecureStorage();
    final keys = SecureKeyStorage(rawStorage);
    final repo = ProviderProfileRepository(db, keys);
    final profile = await repo.createProfile(
      name: '多 Key 服务商',
      baseUrl: 'https://example.invalid/v1',
      protocol: ApiProtocol.openaiCompletions,
      defaultModel: 'test-model',
      models: const [ProfileModel(id: 'test-model')],
    );
    await repo.writeApiKeyEntry(profile.id, 'k1', 'sk-primary-rate-limited');
    await repo.writeApiKeyEntry(profile.id, 'k2', 'sk-backup-healthy-key');
    await repo.saveProfile(
      profile.copyWith(
        gatewayConfig: const ProviderGatewayConfig(
          apiKeyRotationMode: ApiKeyRotationMode.manual,
          activeApiKeyId: 'k1',
          apiKeys: [
            ProviderApiKeyMeta(id: 'k1', label: '主力 Key'),
            ProviderApiKeyMeta(id: 'k2', label: '备用 Key'),
          ],
        ),
      ),
    );

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final attemptedKeys = <String>[];
    final container = ProviderContainer(
      overrides: [
        conversationTitleGeneratorProvider.overrideWith((ref) async => null),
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
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWith((ref) => keys),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(db, tempDir),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) =>
              AttachmentStorage(Directory(p.join(tempDir.path, 'attachments'))),
        ),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (p, key) => _FailoverProvider(key, (used) {
                attemptedKeys.add(used);
                if (used == 'sk-primary-rate-limited') {
                  return Stream<ChatChunk>.error(
                    const ProviderError(
                      ProviderErrorCategory.rateLimit,
                      'rate limit for sk-primary-rate-limited',
                    ),
                  );
                }
                return Stream.fromIterable([
                  const PartStart(partId: 'text_0', kind: PartKind.text),
                  const TextDelta(partId: 'text_0', text: '备用密钥回复成功'),
                  const ResponseEnd(),
                ]);
              }),
        ),
      ],
    );
    final subscription = container.listen(chatControllerProvider, (_, _) {});
    final selectionSubscription = container.listen(
      modelSelectionProvider,
      (_, _) {},
    );
    try {
      await container.read(chatControllerProvider.notifier).send('测试故障切换');
      expect(attemptedKeys, [
        'sk-primary-rate-limited',
        'sk-backup-healthy-key',
      ]);
      final convId = container.read(activeConversationProvider).conversationId!;
      final thread = await ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, tempDir),
      ).watchThread(convId).first;
      final messages = thread!.messages;
      final completedAssistant = messages.where(
        (m) =>
            m.role == ChatRole.assistant && m.status == MessageStatus.completed,
      );
      expect(completedAssistant, hasLength(1));
      expect(
        completedAssistant.single.parts.whereType<TextPart>().single.text,
        '备用密钥回复成功',
      );
      // 首次失败记录中的错误文本也不能包含明文密钥。
      for (final msg in messages) {
        for (final part in msg.parts.whereType<TextPart>()) {
          expect(part.text, isNot(contains('sk-primary-rate-limited')));
          expect(part.text, isNot(contains('sk-backup-healthy-key')));
        }
      }
    } finally {
      selectionSubscription.close();
      subscription.close();
      container.dispose();
      await db.close();
    }
  });

  test('多 API Key 全部鉴权失败时不进入无限重试，且错误信息完整脱敏', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_key_all_fail');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
    );
    final rawStorage = FakeSecureStorage();
    final keys = SecureKeyStorage(rawStorage);
    final repo = ProviderProfileRepository(db, keys);
    final profile = await repo.createProfile(
      name: '全失服务商',
      baseUrl: 'https://example.invalid/v1',
      protocol: ApiProtocol.openaiCompletions,
      defaultModel: 'test-model',
      models: const [ProfileModel(id: 'test-model')],
    );
    await repo.writeApiKeyEntry(profile.id, 'k1', 'sk-dead-key-1111');
    await repo.writeApiKeyEntry(profile.id, 'k2', 'sk-dead-key-2222');
    await repo.saveProfile(
      profile.copyWith(
        gatewayConfig: const ProviderGatewayConfig(
          apiKeyRotationMode: ApiKeyRotationMode.manual,
          activeApiKeyId: 'k1',
          apiKeys: [
            ProviderApiKeyMeta(id: 'k1', label: 'K1'),
            ProviderApiKeyMeta(id: 'k2', label: 'K2'),
          ],
        ),
      ),
    );

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final attemptedKeys = <String>[];
    final container = ProviderContainer(
      overrides: [
        conversationTitleGeneratorProvider.overrideWith((ref) async => null),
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
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWith((ref) => keys),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(db, tempDir),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) =>
              AttachmentStorage(Directory(p.join(tempDir.path, 'attachments'))),
        ),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (p, key) => _FailoverProvider(key, (used) {
                attemptedKeys.add(used);
                return Stream<ChatChunk>.error(
                  ProviderError(
                    ProviderErrorCategory.auth,
                    'invalid key $used',
                  ),
                );
              }),
        ),
      ],
    );
    final subscription = container.listen(chatControllerProvider, (_, _) {});
    final selectionSubscription = container.listen(
      modelSelectionProvider,
      (_, _) {},
    );
    try {
      await container.read(chatControllerProvider.notifier).send('测试全部失败');
      expect(attemptedKeys, ['sk-dead-key-1111', 'sk-dead-key-2222']);
      final convId = container.read(activeConversationProvider).conversationId!;
      final thread = await ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, tempDir),
      ).watchThread(convId).first;
      final messages = thread!.messages;
      for (final msg in messages) {
        for (final part in msg.parts.whereType<TextPart>()) {
          expect(part.text, isNot(contains('sk-dead-key-1111')));
          expect(part.text, isNot(contains('sk-dead-key-2222')));
        }
      }
    } finally {
      selectionSubscription.close();
      subscription.close();
      container.dispose();
      await db.close();
    }
  });
}

class _FailoverProvider implements AiProvider {
  _FailoverProvider(this.apiKey, this.onStream);

  final String apiKey;
  final Stream<ChatChunk> Function(String apiKey) onStream;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) => onStream(apiKey);
}
