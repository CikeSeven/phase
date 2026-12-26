import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/image_generation.dart';
import 'package:phase/data/models/media_generation.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/video_generation.dart';
import 'package:phase/data/repositories/image_generation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/video_generation_repository.dart';
import 'package:phase/features/media_generation/media_generation_settings_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_storage.dart';

void main() {
  testWidgets(
    'MediaGenerationSettingsDialog 支持 Google 原生协议、手填模型 ID、可视化自定义参数与老配置兼容',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);
      final dir = Directory.systemTemp.createTempSync('media_gen_dialog_');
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
      final openaiProfile = ProviderProfile(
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
      final googleProfile = ProviderProfile(
        id: 'prov-google',
        name: 'Google',
        protocol: ApiProtocol.googleGenerativeAi,
        baseUrl: 'https://generativelanguage.googleapis.com',
        requiresKey: false,
        models: const [
          ProfileModel(
            id: 'gemini-2.5-flash-image',
            displayName: 'Nano Banana',
            supportsTools: false,
          ),
          ProfileModel(
            id: 'veo-3.1-generate-preview',
            displayName: 'Veo 3.1',
            supportsTools: false,
          ),
        ],
        createdAt: now,
      );
      await providerRepo.saveProfile(openaiProfile);
      await providerRepo.saveProfile(googleProfile);

      final imageRepo = ImageGenerationRepository(
        settings,
        () async => providerRepo,
      );
      final videoRepo = VideoGenerationRepository(
        settings,
        () async => providerRepo,
      );

      // 1) 深色主题渲染弹窗并验证未选模型不可保存
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            providerProfilesProvider.overrideWith(
              (_) => Stream.value([openaiProfile, googleProfile]),
            ),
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

      // 2) 老版配置（无 image options）自动推断为 OpenAI 图像协议
      await imageRepo.save(
        const MediaGenerationSettings((
          profileId: 'prov-openai',
          modelId: 'gpt-image-1',
        )),
      );
      final openaiBinding = await imageRepo.binding();
      expect(openaiBinding, isNotNull);
      expect(
        openaiBinding!.image!.protocol,
        ImageGenerationProtocol.openaiImages,
      );
      expect(
        openaiBinding.endpoint.toString(),
        'https://api.openai.com/v1/images/generations',
      );

      // 3) Google 原生生图与 Veo 视频协议绑定与端点解析
      await imageRepo.save(
        const MediaGenerationSettings(
          (profileId: 'prov-google', modelId: 'gemini-2.5-flash-image'),
          image: ImageGenerationOptions(
            ImageGenerationProtocol.geminiNative,
            defaultAspectRatio: '16:9',
            defaultSize: '2K',
          ),
        ),
      );
      final googleImageBinding = await imageRepo.binding();
      expect(googleImageBinding, isNotNull);
      expect(
        googleImageBinding!.endpoint.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-image:generateContent',
      );

      await videoRepo.save(
        const MediaGenerationSettings((
          profileId: 'prov-google',
          modelId: 'veo-3.1-generate-preview',
        ), video: VideoGenerationOptions(VideoGenerationProtocol.googleVeo)),
      );
      final googleVideoBinding = await videoRepo.binding();
      expect(googleVideoBinding, isNotNull);
      expect(
        googleVideoBinding!.endpoint.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/veo-3.1-generate-preview:predictLongRunning',
      );

      // 4) 浅色主题重开弹窗：验证已保存配置回显、切换手动填写模型 ID 与可视化添加自定义参数
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('settings-light-reopen'),
          overrides: [
            providerProfilesProvider.overrideWith(
              (_) => Stream.value([openaiProfile, googleProfile]),
            ),
          ],
          child: MaterialApp(
            key: const ValueKey('settings-light-app'),
            theme: AppTheme.light(),
            home: Scaffold(
              body: MediaGenerationSettingsDialog(repository: imageRepo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Gemini 原生生图'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('media-toggle-manual-model')),
      );
      await tester.tap(find.byKey(const ValueKey('media-toggle-manual-model')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('media-manual-model-input')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-manual-model-input')),
        'gemini-3-pro-image-preview',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('media-custom-add-button')),
      );
      await tester.tap(find.byKey(const ValueKey('media-custom-add-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('media-custom-key-input')),
        'seed',
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-custom-desc-input')),
        '随机种子',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('media-custom-add-confirm')),
      );
      await tester.tap(find.byKey(const ValueKey('media-custom-add-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('seed'), findsOneWidget);

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final saved = imageRepo.read();
      expect(saved?.target.modelId, 'gemini-3-pro-image-preview');
      expect(saved?.image?.custom.containsKey('seed'), isTrue);

      // 5) 重开弹窗添加跨服务商备选生图模型、设为默认并验证 catalogBinding 返回多模型
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('settings-presets-scope'),
          overrides: [
            providerProfilesProvider.overrideWith(
              (_) => Stream.value([openaiProfile, googleProfile]),
            ),
          ],
          child: MaterialApp(
            key: const ValueKey('settings-presets-app'),
            theme: AppTheme.light(),
            home: Scaffold(
              body: MediaGenerationSettingsDialog(repository: imageRepo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('media-preset-add-button')),
      );
      await tester.tap(find.byKey(const ValueKey('media-preset-add-button')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('media-preset-toggle-manual')),
      );
      await tester.tap(
        find.byKey(const ValueKey('media-preset-toggle-manual')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('media-preset-model-input')),
        'imagen-4.0-generate-001',
      );
      await tester.enterText(
        find.byKey(const ValueKey('media-preset-note-input')),
        '写实高清照片',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('media-preset-add-confirm')),
      );
      await tester.tap(find.byKey(const ValueKey('media-preset-add-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('imagen-4.0-generate-001'), findsOneWidget);
      expect(find.text('写实高清照片'), findsOneWidget);

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final catalog = await imageRepo.catalogBinding();
      expect(catalog, isNotNull);
      expect(catalog!.hasMultiple, isTrue);
      expect(catalog.choices.map((c) => c.selectorKey).toList(), [
        'gemini-3-pro-image-preview',
        'imagen-4.0-generate-001',
      ]);
      expect(
        catalog.choices[1].binding.image?.protocol,
        ImageGenerationProtocol.googleImagen,
      );
      expect(catalog.choices[1].note, '写实高清照片');
    },
  );
}
