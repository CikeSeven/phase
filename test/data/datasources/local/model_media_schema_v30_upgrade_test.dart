import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/key_store.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';

void main() {
  test(
    'schema v29 → v30 保数据升级补齐 models.supports_audio 与 supports_video 列',
    () async {
      final dir = Directory.systemTemp.createTempSync('phase_v30_upgrade');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      final hexKey = '0123456789abcdef' * 4;
      final dbPath = p.join(dir.path, 'phase.sqlite');

      final bootstrap = openAppDatabase(
        path: dbPath,
        hexKey: hexKey,
        background: false,
      );
      await bootstrap.customStatement('PRAGMA foreign_keys = OFF;');
      await bootstrap.customStatement('DROP TABLE IF EXISTS models;');
      await bootstrap.customStatement('''
      CREATE TABLE models (
        profile_id TEXT NOT NULL,
        model_id TEXT NOT NULL,
        display_name TEXT,
        enabled INTEGER NOT NULL DEFAULT 1,
        supports_reasoning INTEGER NOT NULL DEFAULT 0,
        supports_tools INTEGER NOT NULL DEFAULT 0,
        supports_images INTEGER NOT NULL DEFAULT 0,
        context_window INTEGER,
        max_output_tokens INTEGER,
        temperature REAL,
        top_p REAL,
        extra_body_json TEXT,
        PRIMARY KEY (profile_id, model_id)
      );
    ''');
      await bootstrap.customStatement('''
      INSERT INTO provider_profiles (id, name, protocol, base_url, requires_key, preset_id, created_at)
      VALUES ('p-old', 'Google', 'googleGenerativeAi', 'https://generativelanguage.googleapis.com', 1, 'google', 1700000000);
    ''');
      await bootstrap.customStatement('''
      INSERT INTO models (profile_id, model_id, enabled, supports_reasoning, supports_tools, supports_images)
      VALUES ('p-old', 'gemini-3-pro-preview', 1, 1, 1, 1);
    ''');
      await bootstrap.customStatement('PRAGMA user_version = 29;');
      await bootstrap.close();

      final upgraded = openAppDatabase(
        path: dbPath,
        hexKey: hexKey,
        background: false,
      );
      addTearDown(upgraded.close);

      final versionRow = await upgraded
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(versionRow.read<int>('user_version'), upgraded.schemaVersion);
      expect(upgraded.schemaVersion, greaterThanOrEqualTo(30));

      final repo = ProviderProfileRepository(
        upgraded,
        SecureKeyStorage(_InMemoryKeyStore()),
      );
      final loaded = await repo.getProfile('p-old');
      expect(loaded, isNotNull);
      expect(loaded!.models.single.supportsImages, isTrue);
      expect(loaded.models.single.supportsAudio, isFalse);
      expect(loaded.models.single.supportsVideo, isFalse);

      // 写入开启音频与视频能力并验证持久化往返。
      await repo.saveProfile(
        ProviderProfile(
          id: 'p-old',
          name: 'Google',
          protocol: ApiProtocol.googleGenerativeAi,
          baseUrl: 'https://generativelanguage.googleapis.com',
          presetId: 'google',
          models: const [
            ProfileModel(
              id: 'gemini-3-pro-preview',
              supportsReasoning: true,
              supportsTools: true,
              supportsImages: true,
              supportsAudio: true,
              supportsVideo: true,
            ),
          ],
          createdAt: loaded.createdAt,
        ),
      );
      final updated = await repo.getProfile('p-old');
      expect(updated!.models.single.supportsAudio, isTrue);
      expect(updated.models.single.supportsVideo, isTrue);
    },
  );
}

class _InMemoryKeyStore implements KeyStore {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}
