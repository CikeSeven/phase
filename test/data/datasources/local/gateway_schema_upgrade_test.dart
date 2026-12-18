import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../../support/fake_secure_storage.dart';

const _dbKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [true, false]) {
    test('schema 18 升 19 保留既有服务商与模型并支持高级连接参数与全量密文清理 ($background)', () async {
      final dir = Directory.systemTemp.createTempSync('phase_gateway_upgrade');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/phase.sqlite';
      final rawSecure = FakeSecureStorage();
      final secure = SecureKeyStorage(rawSecure);

      var db = openAppDatabase(path: path, hexKey: _dbKey, background: false);
      final initialRepo = ProviderProfileRepository(db, secure);
      final seeded = await initialRepo.createProfile(
        name: '旧版服务商',
        baseUrl: 'https://api.anthropic.com',
        protocol: ApiProtocol.anthropicMessages,
        presetId: 'anthropic',
        defaultModel: 'claude-sonnet-4-5',
        models: const [
          ProfileModel(
            id: 'claude-sonnet-4-5',
            contextWindow: 200000,
            temperature: 0.7,
          ),
        ],
      );
      await initialRepo.writeApiKey(seeded.id, 'sk-ant-legacy-9999');
      await db.close();

      // 回退模拟真实 schema 18 表结构（移除 v19 新增的 gateway_config_json / top_p / extra_body_json）。
      final old = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_dbKey));
      old.execute('PRAGMA foreign_keys = OFF');
      old.execute('''
          CREATE TABLE provider_profiles_v18 (
            id TEXT NOT NULL PRIMARY KEY,
            name TEXT NOT NULL,
            protocol TEXT NOT NULL,
            base_url TEXT NOT NULL,
            requires_key INTEGER NOT NULL DEFAULT 1,
            preset_id TEXT NOT NULL DEFAULT 'custom',
            default_model TEXT,
            compat_json TEXT,
            created_at INTEGER NOT NULL
          )
        ''');
      old.execute('''
          INSERT INTO provider_profiles_v18 (
            id, name, protocol, base_url, requires_key, preset_id, default_model, compat_json, created_at
          )
          SELECT id, name, protocol, base_url, requires_key, preset_id, default_model, compat_json, created_at
          FROM provider_profiles
        ''');
      old.execute('DROP TABLE provider_profiles');
      old.execute(
        'ALTER TABLE provider_profiles_v18 RENAME TO provider_profiles',
      );

      old.execute('''
          CREATE TABLE models_v18 (
            profile_id TEXT NOT NULL REFERENCES provider_profiles(id) ON DELETE CASCADE,
            model_id TEXT NOT NULL,
            display_name TEXT,
            enabled INTEGER NOT NULL DEFAULT 1,
            supports_reasoning INTEGER NOT NULL DEFAULT 0,
            supports_tools INTEGER NOT NULL DEFAULT 0,
            supports_images INTEGER NOT NULL DEFAULT 0,
            context_window INTEGER,
            max_output_tokens INTEGER,
            temperature REAL,
            PRIMARY KEY (profile_id, model_id)
          )
        ''');
      old.execute('''
          INSERT INTO models_v18 (
            profile_id, model_id, display_name, enabled, supports_reasoning,
            supports_tools, supports_images, context_window, max_output_tokens, temperature
          )
          SELECT profile_id, model_id, display_name, enabled, supports_reasoning,
                 supports_tools, supports_images, context_window, max_output_tokens, temperature
          FROM models
        ''');
      old.execute('DROP TABLE models');
      old.execute('ALTER TABLE models_v18 RENAME TO models');
      old.execute('PRAGMA user_version = 18');
      old.execute('PRAGMA foreign_keys = ON');
      old.close();

      // 以 v19 打开并校验升级完整性 + 读写往返。
      db = openAppDatabase(path: path, hexKey: _dbKey, background: background);
      try {
        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          db.schemaVersion,
        );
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

        final repo = ProviderProfileRepository(db, secure);
        final migrated = await repo.getProfile(seeded.id);
        expect(migrated, isNotNull);
        expect(migrated!.name, '旧版服务商');
        expect(migrated.gatewayConfig.apiKeys, isEmpty);
        expect(migrated.gatewayConfig.customHeaders, isEmpty);
        expect(migrated.gatewayConfig.proxy.mode, ProxyMode.system);
        expect(migrated.models.single.temperature, 0.7);
        expect(migrated.models.single.topP, isNull);
        expect(migrated.models.single.extraBody, isNull);

        // 写入完整高级连接配置、多 Key、加密请求头、SOCKS5 代理凭据与模型透传参数。
        await repo.writeApiKeyEntry(seeded.id, 'k1', 'sk-pool-first-1111');
        await repo.writeApiKeyEntry(seeded.id, 'k2', 'sk-pool-second-2222');
        await repo.writeHeaderSecret('hdr-ref-1', 'Bearer gateway-secret-1');
        await repo.writeHeaderSecret('hdr-ref-2', 'org-secret-2');
        await repo.writeProxyCredentials(
          'proxy-ref-1',
          const ProxyCredentials(username: 'u1', password: 'p1'),
        );

        final updated = migrated.copyWith(
          gatewayConfig: const ProviderGatewayConfig(
            anthropicCacheRetention: AnthropicCacheRetention.long,
            apiKeyRotationMode: ApiKeyRotationMode.roundRobin,
            activeApiKeyId: 'k1',
            apiKeys: [
              ProviderApiKeyMeta(id: 'k1', label: '主力', hint: 'sk-p...1111'),
              ProviderApiKeyMeta(id: 'k2', label: '备用', hint: 'sk-p...2222'),
            ],
            customHeaders: [
              ProviderHeaderMeta(
                id: 'h1',
                name: 'X-Gateway-Auth',
                secretRef: 'hdr-ref-1',
              ),
              ProviderHeaderMeta(
                id: 'h2',
                name: 'X-Org-Id',
                secretRef: 'hdr-ref-2',
              ),
            ],
            proxy: ProviderProxyConfig(
              mode: ProxyMode.socks5,
              host: '127.0.0.1',
              port: 1080,
              credentialsRef: 'proxy-ref-1',
            ),
            timeouts: ProviderTimeoutConfig(
              connectTimeoutSeconds: 20,
              firstByteTimeoutSeconds: 900,
              chunkIdleTimeoutSeconds: 240,
            ),
          ),
          models: [
            migrated.models.single.withSettings(
              topP: 0.96,
              extraBody: const {
                'seed': 42,
                'metadata': {'tier': 'pro'},
              },
            ),
          ],
        );
        await repo.saveProfile(updated);
      } finally {
        await db.close();
      }

      // 重开验证持久化往返，并确保数据库明文列不含任何敏感密文，随后删除服务商校验零残留。
      db = openAppDatabase(path: path, hexKey: _dbKey, background: background);
      try {
        final repo = ProviderProfileRepository(db, secure);
        final loaded = await repo.getProfile(seeded.id);
        expect(loaded, isNotNull);
        expect(
          loaded!.gatewayConfig.anthropicCacheRetention,
          AnthropicCacheRetention.long,
        );
        expect(
          loaded.gatewayConfig.apiKeyRotationMode,
          ApiKeyRotationMode.roundRobin,
        );
        expect(loaded.gatewayConfig.apiKeys, hasLength(2));
        expect(loaded.gatewayConfig.customHeaders, hasLength(2));
        expect(loaded.gatewayConfig.proxy.mode, ProxyMode.socks5);
        expect(loaded.gatewayConfig.proxy.credentialsRef, 'proxy-ref-1');
        expect(
          loaded.gatewayConfig.timeouts,
          const ProviderTimeoutConfig(
            connectTimeoutSeconds: 20,
            firstByteTimeoutSeconds: 900,
            chunkIdleTimeoutSeconds: 240,
          ),
        );
        expect(loaded.models.single.topP, 0.96);
        expect(loaded.models.single.extraBody, {
          'seed': 42,
          'metadata': {'tier': 'pro'},
        });

        // 校验数据库原始 JSON 列不含任何密钥、头值或代理密码明文。
        final rawJson =
            (await db
                    .customSelect(
                      'SELECT gateway_config_json FROM provider_profiles WHERE id = ?',
                      variables: [Variable.withString(seeded.id)],
                    )
                    .getSingle())
                .read<String?>('gateway_config_json') ??
            '';
        expect(rawJson, isNot(contains('sk-pool-first-1111')));
        expect(rawJson, isNot(contains('sk-pool-second-2222')));
        expect(rawJson, isNot(contains('gateway-secret-1')));
        expect(rawJson, isNot(contains('org-secret-2')));
        expect(rawJson, isNot(contains('p1')));

        // 删除服务商必须连同所有旧单 Key、密钥池、自定义加密头、代理凭据一并清空。
        await repo.deleteProfile(seeded.id);
        expect(await repo.getProfile(seeded.id), isNull);
        expect(rawSecure.values, isEmpty);
      } finally {
        await db.close();
      }
    });
  }
}
