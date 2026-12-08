import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/media_generation.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/repositories/image_generation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/media_generation/media_generation_settings_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_storage.dart';

void main() {
  testWidgets('MediaGenerationSettingsDialog 深浅主题渲染并保存图像生成绑定', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsStorage(prefs);
    final dir = Directory.systemTemp.createTempSync('media_gen_dialog');
    final db = openAppDatabase(
      path: '${dir.path}/phase.sqlite',
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    final providerRepo = ProviderProfileRepository(
      db,
      SecureKeyStorage(FakeSecureStorage()),
    );
    addTearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });

    final now = DateTime.now();
    final profile = ProviderProfile(
      id: 'prov-openai',
      name: 'OpenAI',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.openai.com/v1',
      requiresKey: false,
      models: const [
        ProfileModel(
          id: 'gpt-image-1',
          displayName: 'GPT Image 1',
          supportsTools: false,
        ),
      ],
      createdAt: now,
    );
    await providerRepo.saveProfile(profile);
    final imageRepo = ImageGenerationRepository(
      settings,
      () async => providerRepo,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          providerProfilesProvider.overrideWith((_) => Stream.value([profile])),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: ThemeMode.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) =>
                      MediaGenerationSettingsDialog(repository: imageRepo),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('图像生成'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(imageRepo.read(), isNull);

    await imageRepo.save(
      const MediaGenerationSettings((
        profileId: 'prov-openai',
        modelId: 'gpt-image-1',
      )),
    );
    expect(imageRepo.read()?.target.modelId, 'gpt-image-1');
    final resolvedBinding = await imageRepo.binding();
    expect(resolvedBinding, isNotNull);
    expect(
      resolvedBinding!.endpoint.toString(),
      'https://api.openai.com/v1/images/generations',
    );
  });
}
