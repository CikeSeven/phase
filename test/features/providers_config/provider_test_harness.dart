import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/key_store.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/datasources/remote/models_dev_client.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/providers_config/provider_edit_page.dart';
import 'package:phase/features/providers_config/provider_ui.dart';
import 'package:phase/features/providers_config/providers_page.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';

class ProviderTestHarness {
  ProviderTestHarness({this.profileStream, this.openCatalogCache}) {
    repository = ProviderProfileRepository(
      database,
      SecureKeyStorage(keyStorage),
    );
    router = GoRouter(
      initialLocation: '/settings/providers',
      routes: [
        GoRoute(
          path: '/settings/providers',
          pageBuilder: (_, state) => MaterialPage<void>(
            key: state.pageKey,
            child: const ProvidersPage(),
          ),
          routes: [
            GoRoute(
              path: 'new',
              pageBuilder: (_, state) => MaterialPage<void>(
                key: state.pageKey,
                child: const ProviderEditPage(),
              ),
            ),
            GoRoute(
              path: ':id',
              pageBuilder: (_, state) => MaterialPage<void>(
                key: state.pageKey,
                child: ProviderEditPage(profileId: state.pathParameters['id']),
              ),
            ),
          ],
        ),
      ],
    );
  }

  final Stream<List<ProviderProfile>> Function()? profileStream;
  final Future<ModelCatalogCache> Function()? openCatalogCache;
  final database = AppDatabase(NativeDatabase.memory());
  final keyStorage = MemoryKeyStorage();
  final provider = FakeAiProvider();
  final modelsDev = FakeModelsDevClient();
  final catalogDir = Directory.systemTemp.createTempSync(
    'phase_provider_catalog',
  );
  final requests = <({ProviderProfile profile, String apiKey})>[];
  late final ProviderProfileRepository repository;
  late final ProviderContainer container;
  late final GoRouter router;

  Future<void> dispose() async {
    router.dispose();
    container.dispose();
    await database.close();
    if (catalogDir.existsSync()) catalogDir.deleteSync(recursive: true);
  }

  Future<void> seed(
    WidgetTester tester, {
    String id = 'p1',
    String name = '我的服务商',
    String baseUrl = 'https://example.com/v1',
    String presetId = 'custom',
    ApiProtocol protocol = ApiProtocol.openaiCompletions,
    bool requiresKey = true,
    List<ProfileModel> models = const [],
    String? defaultModel,
    OpenAiCompat? compatOverrides,
    ProviderGatewayConfig gatewayConfig = const ProviderGatewayConfig(),
    String? apiKey,
  }) async {
    await tester.runAsync(() async {
      await repository.saveProfile(
        ProviderProfile(
          id: id,
          name: name,
          protocol: protocol,
          baseUrl: baseUrl,
          requiresKey: requiresKey,
          presetId: presetId,
          models: models,
          defaultModel: defaultModel,
          compatOverrides: compatOverrides,
          gatewayConfig: gatewayConfig,
          createdAt: DateTime.now(),
        ),
      );
      if (apiKey != null) await repository.writeApiKey(id, apiKey);
    });
  }

  Future<void> pump(
    WidgetTester tester, {
    ThemeData? theme,
    Size size = const Size(360, 800),
    double scale = 1,
    double keyboard = 0,
    bool settle = true,
    Map<String, Object> preferences = const {},
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    setKeyboard(tester, keyboard);
    addTearDown(tester.view.reset);
    // providerProfiles 现在会等待推理标记迁移，迁移依赖设置存储。
    SharedPreferences.setMockInitialValues(preferences);
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [
        providerProfileRepositoryProvider.overrideWith((ref) => repository),
        sharedPreferencesProvider.overrideWith((ref) => prefs),
        aiProviderFactoryProvider.overrideWith(
          (ref) => (profile, apiKey) {
            requests.add((profile: profile, apiKey: apiKey));
            return provider;
          },
        ),
        modelCatalogCacheProvider.overrideWith(
          (ref) async => openCatalogCache == null
              ? ModelCatalogCache(catalogDir)
              : await openCatalogCache!(),
        ),
        modelsDevClientProvider.overrideWith((ref) => modelsDev),
        if (profileStream != null)
          providerProfilesProvider.overrideWith((ref) => profileStream!()),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: theme ?? AppTheme.light(),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
      ),
    );
    if (settle) {
      await settleProviderUi(tester);
      // 目录 provider 的 rootBundle/缓存读取是真实异步（含文件 I/O），
      // 需在真实事件循环里等它解析完再断言状态行。
      await settleCatalog(tester);
    }
  }

  Future<void> settleCatalog(WidgetTester tester) => pumpProviderUntil(
    tester,
    () {
      final catalog = container.read(modelCatalogProvider);
      final buttons = keyed('refresh-model-catalog').evaluate();
      final widget = buttons.isEmpty ? null : buttons.single.widget;
      final busy = switch (widget) {
        InkWell(:final onTap) => onTap == null,
        IconButton(:final onPressed) => onPressed == null,
        _ => false,
      };
      return !catalog.isLoading && !busy;
    },
    describe: () =>
        'catalog=${container.read(modelCatalogProvider)}, '
        'cache=${container.read(modelCatalogCacheProvider)}, '
        'buttons=${keyed('refresh-model-catalog').evaluate().length}',
  );
}

/// 真实 IO 与 fake-async 微任务交替推进，按完成状态等待，而不是固定帧数猜测。
Future<void> pumpProviderUntil(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? describe,
}) async {
  for (var i = 0; i < 240; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  final detail = describe == null ? '' : ' (${describe()})';
  fail('配置页面异步操作未完成$detail');
}

class MemoryKeyStorage implements KeyStore {
  final keys = <String, String>{};
  Object? readError;
  Object? writeError;
  Object? deleteError;
  Completer<void>? writeGate;
  int writeCount = 0;
  int deleteCount = 0;

  @override
  Future<String?> read(String key) async {
    if (readError case final error?) throw error;
    return keys[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    await writeGate?.future;
    if (writeError case final error?) throw error;
    keys[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleteCount++;
    if (deleteError case final error?) throw error;
    keys.remove(key);
  }
}

class FakeAiProvider implements AiProvider {
  Future<List<ProfileModel>> Function() listModelsHandler = () async =>
      const [];
  int listModelsCount = 0;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async {
    listModelsCount++;
    return await listModelsHandler();
  }

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) =>
      throw StateError('配置页面不应调用生成接口');
}

/// 目录拉取替身：记录调用，默认返回"未变化"。
class FakeModelsDevClient extends ModelsDevClient {
  FakeModelsDevClient() : super(dio: Dio());

  Future<ModelsDevFetchResult> Function({String? etag}) handler = ({
    etag,
  }) async => ModelsDevNotModified();
  int fetchCount = 0;
  String? lastEtag;
  CancelToken? lastCancellation;

  @override
  Future<ModelsDevFetchResult> fetch({String? etag, CancelToken? cancelToken}) {
    fetchCount++;
    lastEtag = etag;
    lastCancellation = cancelToken;
    return handler(etag: etag);
  }
}

Finder keyed(String value) => find.byKey(ValueKey(value), skipOffstage: false);
Finder get baseUrlField => find.ancestor(
  of: find.byWidgetPredicate(
    (widget) =>
        widget is InputDecorator &&
        widget.decoration.hintText == 'https://example.com/v1',
  ),
  matching: find.byType(TextFormField),
);

bool modelEnabledValue(WidgetTester tester, String id) =>
    tester.widget<AppElasticSwitch>(keyed('enabled-$id')).value;

bool modelCapabilitySelected(WidgetTester tester, String key) =>
    tester
        .widget<Semantics>(
          find
              .descendant(of: keyed(key), matching: find.byType(Semantics))
              .first,
        )
        .properties
        .selected ??
    false;

Future<void> settleProviderUi(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });
  await tester.pumpAndSettle();
}

Future<void> settleProviderAutoSave(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 450));
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    });
    await tester.pump(const Duration(milliseconds: 40));
    if (find.text('保存中…').evaluate().isEmpty) {
      await settleProviderUi(tester);
      return;
    }
  }
  fail('服务商自动保存未完成');
}

Future<void> revealProviderControl(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    final view = [
      keyed('preset-scroll'),
      keyed('provider-edit-scroll'),
      keyed('providers-scroll'),
    ].firstWhere((view) => view.evaluate().isNotEmpty);
    await tester.scrollUntilVisible(
      finder,
      240,
      scrollable: find
          .descendant(of: view, matching: find.byType(Scrollable))
          .first,
      maxScrolls: 80,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
}

Future<void> tapProviderControl(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
  Alignment alignment = Alignment.center,
}) async {
  await revealProviderControl(tester, finder);
  expect(finder.hitTestable(at: alignment), findsOneWidget);
  final rect = tester.getRect(finder);
  await tester.tapAt(rect.topLeft + alignment.alongSize(rect.size));
  if (settle) {
    await settleProviderUi(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

Future<void> fillProviderField(
  WidgetTester tester,
  Finder finder,
  String text, {
  bool settle = true,
}) async {
  await revealProviderControl(tester, finder);
  await tester.enterText(finder, text);
  if (settle) {
    await settleProviderUi(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> choosePreset(WidgetTester tester, String id) async {
  await tapProviderControl(tester, keyed('choose-provider-preset'));
  await fillProviderField(tester, keyed('preset-search'), id);
  await tapProviderControl(tester, keyed('preset-$id'));
}

Future<void> chooseProtocol(
  WidgetTester tester,
  ApiProtocol protocol, {
  bool pendingRequest = false,
}) async {
  await tapProviderControl(
    tester,
    keyed('choose-protocol'),
    settle: !pendingRequest,
  );
  if (pendingRequest) {
    // 获取中的进度动画让 pumpAndSettle 永不稳定，手动推完 420ms 菜单展开动画。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
  }
  await tapProviderControl(
    tester,
    find.widgetWithText(MenuItemButton, ProviderUi.protocolLabel(protocol)),
  );
  expect(currentProtocolLabel(tester), ProviderUi.protocolLabel(protocol));
}

/// 当前表单上展示的协议标签文本。
String currentProtocolLabel(WidgetTester tester) =>
    (tester
                .widget<InputDecorator>(
                  find.descendant(
                    of: keyed('choose-protocol'),
                    matching: find.byType(InputDecorator),
                  ),
                )
                .child!
            as Text)
        .data!;

void setKeyboard(WidgetTester tester, double keyboard) {
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  tester.view.padding = FakeViewPadding(
    top: 24,
    bottom: keyboard == 0 ? 24 : 0,
  );
}

Future<void> searchModels(WidgetTester tester, String query) async {
  if (keyed('provider-model-search').evaluate().isEmpty) return;
  await fillProviderField(tester, keyed('provider-model-search'), query);
}

Future<void> addModel(
  WidgetTester tester,
  String id, {
  bool toggleReasoning = false,
}) async {
  await tapProviderControl(tester, keyed('add-provider-model'));
  await fillProviderField(tester, keyed('new-model-id'), id);
  if (toggleReasoning) {
    await tapProviderControl(tester, keyed('new-model-reasoning'));
  }
  await tapProviderControl(tester, keyed('confirm-add-model'));
}
