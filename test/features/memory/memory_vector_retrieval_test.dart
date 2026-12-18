import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/memory_vector_codec.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/memory/memory_embedding_service.dart';
import 'package:phase/features/memory/memory_retrieval_service.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/embedding_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_storage.dart';

class _CapturedHttpRequest {
  const _CapturedHttpRequest({
    required this.uri,
    required this.method,
    required this.headers,
    required this.body,
  });

  final Uri uri;
  final String method;
  final Map<String, dynamic> headers;
  final Map<String, dynamic>? body;
}

class _MockEmbeddingHttpAdapter implements HttpClientAdapter {
  _MockEmbeddingHttpAdapter(this.handler);

  Future<ResponseBody> Function(
    _CapturedHttpRequest request,
    Future<void>? cancelFuture,
  )
  handler;

  final List<_CapturedHttpRequest> recorded = [];

  int get requestCount => recorded.length;

  void reset() => recorded.clear();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    Map<String, dynamic>? bodyMap;
    if (requestStream != null) {
      final bytes = <int>[];
      await for (final chunk in requestStream) {
        bytes.addAll(chunk);
      }
      if (bytes.isNotEmpty) {
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is Map) {
          bodyMap = Map<String, dynamic>.from(decoded);
        }
      }
    } else if (options.data is Map) {
      bodyMap = Map<String, dynamic>.from(options.data as Map);
    }
    final captured = _CapturedHttpRequest(
      uri: options.uri,
      method: options.method,
      headers: Map<String, dynamic>.from(options.headers),
      body: bodyMap,
    );
    recorded.add(captured);
    return handler(captured, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Object payload, {int statusCode = 200}) =>
    ResponseBody.fromString(
      jsonEncode(payload),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

Dio _dioWithAdapter(HttpClientAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

/// 绕过 JSON 序列化限制的拦截 Dio，用于向真实协议解析器注入 NaN / Infinity 等非有限浮点响应。
Dio _dioWithDirectData(Object? Function(RequestOptions options) responder) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<Object?>(
            requestOptions: options,
            statusCode: 200,
            data: responder(options),
          ),
        );
      },
    ),
  );
  return dio;
}

class _ScriptedEmbeddingProvider implements EmbeddingProvider {
  _ScriptedEmbeddingProvider({required this.profile, required this.onEmbed});

  final ProviderProfile profile;
  final Future<EmbeddingBatchResult> Function(
    EmbeddingRequest request,
    String modelKey,
    CancelToken? cancelToken,
  )
  onEmbed;

  @override
  ApiProtocol get protocol => profile.protocol;

  @override
  bool get isSupported => profile.protocol != ApiProtocol.anthropicMessages;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) =>
      buildEmbeddingModelKey(
        profileId: profile.id,
        endpointFingerprint: computeEndpointFingerprint(profile.baseUrl),
        modelId: modelId,
        outputDimension: outputDimension,
        encodingProfile: 'openai_float',
      );

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) {
    final key = modelKeyFor(
      modelId: request.modelId,
      outputDimension: request.outputDimension,
    );
    return onEmbed(request, key, cancelToken);
  }
}

class _NoopToolStorage implements ToolStorage {
  _NoopToolStorage(this.root);
  final String root;

  @override
  String artifactsDirectory(String conversationId) => root;

  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

String _resolvedText(ResolvedMessage? message) {
  if (message == null) return '';
  return [
    for (final part in message.parts)
      if (part is ResolvedText) part.text,
  ].join('\n');
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late MemoryRepository memories;
  late PersonalizationRepository personalization;
  late AssistantRepository assistants;
  late ProviderProfileRepository profiles;
  late ModelRequestRepository requests;
  late SecureKeyStorage keys;
  late SettingsStorage settings;
  late ToolStorage toolStorage;
  late DateTime currentClock;

  late ProviderProfile openaiProfile;
  late ProviderProfile openaiResponsesProfile;
  late ProviderProfile googleProfile;
  late ProviderProfile anthropicProfile;
  late Assistant defaultAssistant;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    settings = SettingsStorage(prefs);

    dir = Directory.systemTemp.createTempSync('phase_mem_vec');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    memories = MemoryRepository(db);
    personalization = PersonalizationRepository(db);
    assistants = AssistantRepository(db);
    keys = SecureKeyStorage(FakeSecureStorage());
    profiles = ProviderProfileRepository(db, keys);
    requests = ModelRequestRepository(db);
    toolStorage = _NoopToolStorage(dir.path);
    currentClock = DateTime(2026, 6, 15, 10, 0, 0);

    openaiProfile = ProviderProfile(
      id: 'p-openai',
      name: 'OpenAI',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://openai.example/v1',
      requiresKey: true,
      models: const [
        ProfileModel(id: 'text-embedding-3-small'),
        ProfileModel(id: 'text-embedding-3-large'),
      ],
      createdAt: DateTime(2026),
    );
    openaiResponsesProfile = ProviderProfile(
      id: 'p-openai-resp',
      name: 'OpenAI Responses',
      protocol: ApiProtocol.openaiResponses,
      baseUrl: 'https://responses.example/v1',
      requiresKey: true,
      models: const [ProfileModel(id: 'text-embedding-3-small')],
      createdAt: DateTime(2026),
    );
    googleProfile = ProviderProfile(
      id: 'p-google',
      name: 'Google',
      protocol: ApiProtocol.googleGenerativeAi,
      baseUrl: 'https://generativelanguage.googleapis.com',
      requiresKey: true,
      models: const [ProfileModel(id: 'text-embedding-004')],
      createdAt: DateTime(2026),
    );
    anthropicProfile = ProviderProfile(
      id: 'p-anthropic',
      name: 'Anthropic',
      protocol: ApiProtocol.anthropicMessages,
      baseUrl: 'https://api.anthropic.com',
      requiresKey: true,
      models: const [ProfileModel(id: 'claude-sonnet-4')],
      createdAt: DateTime(2026),
    );

    await profiles.saveProfile(openaiProfile);
    await profiles.saveProfile(openaiResponsesProfile);
    await profiles.saveProfile(googleProfile);
    await profiles.saveProfile(anthropicProfile);
    await keys.write(openaiProfile.id, 'sk-openai-secret');
    await keys.write(openaiResponsesProfile.id, 'sk-resp-secret');
    await keys.write(googleProfile.id, 'AIza-google-secret');
    await keys.write(anthropicProfile.id, 'sk-ant-secret');

    defaultAssistant = Assistant(
      id: 'a1',
      name: '研发助手',
      systemPrompt: '',
      memoryScope: MemoryScope.assistantAndGlobal,
      contextPolicy: const AssistantContextPolicy(),
      createdAt: DateTime(2026),
    );
    await assistants.save(defaultAssistant);
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String expectedModelKeyFor(
    ProviderProfile profile,
    String modelId, {
    int? outputDimension,
  }) {
    final encodingProfile = profile.protocol == ApiProtocol.googleGenerativeAi
        ? 'google_retrieval_paired'
        : 'openai_float';
    return buildEmbeddingModelKey(
      profileId: profile.id,
      endpointFingerprint: computeEndpointFingerprint(profile.baseUrl),
      modelId: modelId,
      outputDimension: outputDimension,
      encodingProfile: encodingProfile,
    );
  }

  Future<
    ({
      GlobalPersonalizationSettings global,
      EffectiveContextPolicy policy,
      String modelKey,
    })
  >
  configureEmbedding({
    required ProviderProfile profile,
    required String modelId,
    int? outputDimension = 4,
    bool semanticHybridEnabled = true,
    bool authorized = true,
    bool allowQuery = true,
    bool allowNew = true,
    bool allowBackfill = true,
    Set<MemoryScopeType> authorizedScopes = const {
      MemoryScopeType.global,
      MemoryScopeType.assistant,
      MemoryScopeType.project,
    },
    bool dreamingAllowCrossProvider = false,
  }) async {
    final currentRouting = settings.readModelRouting();
    final nextRouting = currentRouting
        .withBinding(
          ModelRoutingRole.memoryEmbedding,
          ModelSelection(profileId: profile.id, modelId: modelId),
        )
        .copyWith(
          memoryEmbeddingOutputDimension: outputDimension,
          clearMemoryEmbeddingOutputDimension: outputDimension == null,
        );
    await settings.writeModelRouting(nextRouting);

    final auth = EmbeddingOutboundAuthorization(
      authorized: authorized,
      profileId: authorized ? profile.id : null,
      endpointFingerprint: authorized
          ? computeEndpointFingerprint(profile.baseUrl)
          : null,
      modelId: authorized ? modelId : null,
      allowQueryEmbedding: authorized && allowQuery,
      allowNewMemoryEmbedding: authorized && allowNew,
      allowHistoricalBackfill: authorized && allowBackfill,
      authorizedScopes: authorized ? authorizedScopes : const {},
      authorizedAt: authorized ? currentClock : null,
    );
    final savedGlobal = await personalization.save(
      GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
        proactiveInjectionEnabled: true,
        semanticHybridEnabled: semanticHybridEnabled,
        dreaming: DreamingConfig(
          allowCrossProvider: dreamingAllowCrossProvider,
        ),
        embeddingAuthorization: auth,
      ),
    );
    final policy = resolveEffectiveContextPolicy(
      global: savedGlobal,
      assistantPolicy: defaultAssistant.contextPolicy,
      hasProject: true,
    );
    return (
      global: savedGlobal,
      policy: policy,
      modelKey: expectedModelKeyFor(
        profile,
        modelId,
        outputDimension: outputDimension,
      ),
    );
  }

  MemoryEmbeddingService makeEmbeddingService(
    EmbeddingProvider Function(ProviderProfile, String) factory,
  ) => MemoryEmbeddingService(
    memories: memories,
    personalization: personalization,
    profiles: profiles,
    settings: settings,
    keys: keys,
    requests: requests,
    buildProvider: factory,
    clock: () => currentClock,
  );

  EmbeddingProvider Function(ProviderProfile, String) adapterBackedFactory(
    Dio dio,
  ) =>
      (profile, apiKey) => switch (profile.protocol) {
        ApiProtocol.openaiCompletions || ApiProtocol.openaiResponses =>
          OpenAiEmbeddingProvider(profile: profile, apiKey: apiKey, dio: dio),
        ApiProtocol.googleGenerativeAi => GoogleEmbeddingProvider(
          profile: profile,
          apiKey: apiKey,
          dio: dio,
        ),
        ApiProtocol.anthropicMessages => const UnsupportedEmbeddingProvider(
          ApiProtocol.anthropicMessages,
        ),
      };

  ToolContext toolCtx() => ToolContext(
    conversationId: 'conv-1',
    runId: 'run-1',
    toolCallId: 'tc-1',
    storage: toolStorage,
    attachments: const [],
    workspaceDirectory: dir.path,
  );

  group('1. 协议适配层（OpenAI / Google / Anthropic）', () {
    test(
      'OpenAI 兼容 /embeddings（Completions 与 Responses）正常批响应并正确归位乱序 index',
      () async {
        final adapter = _MockEmbeddingHttpAdapter((req, _) async {
          return _jsonBody({
            'object': 'list',
            'model': 'text-embedding-3-small-2026',
            'data': [
              {
                'object': 'embedding',
                'index': 1,
                'embedding': [0.0, 1.0, 0.0, 0.0],
              },
              {
                'object': 'embedding',
                'index': 0,
                'embedding': [1.0, 0.0, 0.0, 0.0],
              },
            ],
            'usage': {'prompt_tokens': 18, 'total_tokens': 18},
          });
        });

        final provider = OpenAiEmbeddingProvider(
          profile: openaiProfile,
          apiKey: 'sk-openai-secret',
          dio: _dioWithAdapter(adapter),
        );
        final res = await provider.embed(
          const EmbeddingRequest(
            modelId: 'text-embedding-3-small',
            inputs: ['first text', 'second text'],
            taskType: EmbeddingTaskType.document,
            outputDimension: 4,
          ),
        );

        expect(adapter.requestCount, 1);
        final sent = adapter.recorded.single;
        expect(sent.uri.toString(), 'https://openai.example/v1/embeddings');
        expect(sent.headers['Authorization'], 'Bearer sk-openai-secret');
        expect(sent.body?['model'], 'text-embedding-3-small');
        expect(sent.body?['input'], ['first text', 'second text']);
        expect(sent.body?['encoding_format'], 'float');
        expect(sent.body?['dimensions'], 4);

        // 乱序 [1, 0] 必须按 index 准确归位。
        expect(res.dimension, 4);
        expect(res.vectors, [
          [1.0, 0.0, 0.0, 0.0],
          [0.0, 1.0, 0.0, 0.0],
        ]);
        expect(res.responseModelId, 'text-embedding-3-small-2026');
        expect(res.usage?.promptTokens, 18);
        expect(res.modelKey, isNot(contains('sk-openai-secret')));

        // OpenAI Responses 协议同样走 /embeddings 且不同端点拥有独立 modelKey。
        final respProvider = OpenAiEmbeddingProvider(
          profile: openaiResponsesProfile,
          apiKey: 'sk-resp-secret',
          dio: _dioWithAdapter(adapter),
        );
        final respRes = await respProvider.embed(
          const EmbeddingRequest(
            modelId: 'text-embedding-3-small',
            inputs: ['a', 'b'],
            outputDimension: 4,
          ),
        );
        expect(
          adapter.recorded.last.uri.toString(),
          'https://responses.example/v1/embeddings',
        );
        expect(respRes.modelKey, isNot(equals(res.modelKey)));
      },
    );

    test(
      'OpenAI 兼容 /embeddings 拒绝数量不符、重复/越界/缺失 index、零向量、NaN/Inf、维度不符且不落库',
      () async {
        Future<void> expectRejected(
          Object? rawPayload, {
          List<String> inputs = const ['a', 'b'],
          int? outputDimension = 4,
        }) async {
          final provider = OpenAiEmbeddingProvider(
            profile: openaiProfile,
            apiKey: 'sk-openai-secret',
            dio: _dioWithDirectData((_) => rawPayload),
          );
          await expectLater(
            provider.embed(
              EmbeddingRequest(
                modelId: 'text-embedding-3-small',
                inputs: inputs,
                outputDimension: outputDimension,
              ),
            ),
            throwsA(isA<ProviderError>()),
          );
        }

        // 条数不符（少于或多于输入条数）
        await expectRejected({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
          ],
        });
        await expectRejected({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 1,
              'embedding': [0.0, 1.0, 0.0, 0.0],
            },
            {
              'index': 2,
              'embedding': [0.0, 0.0, 1.0, 0.0],
            },
          ],
        });

        // 重复 index、负越界、上界越界与缺失 index
        await expectRejected({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 0,
              'embedding': [0.0, 1.0, 0.0, 0.0],
            },
          ],
        });
        await expectRejected({
          'data': [
            {
              'index': -1,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 0,
              'embedding': [0.0, 1.0, 0.0, 0.0],
            },
          ],
        });
        await expectRejected({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 2,
              'embedding': [0.0, 1.0, 0.0, 0.0],
            },
          ],
        });
        await expectRejected({
          'data': [
            {
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 1,
              'embedding': [0.0, 1.0, 0.0, 0.0],
            },
          ],
        });

        // 零向量
        await expectRejected(
          {
            'data': [
              {
                'index': 0,
                'embedding': [0.0, 0.0, 0.0, 0.0],
              },
            ],
          },
          inputs: const ['single'],
        );

        // NaN / +Inf / -Inf
        for (final bad in [
          double.nan,
          double.infinity,
          double.negativeInfinity,
        ]) {
          await expectRejected(
            {
              'data': [
                {
                  'index': 0,
                  'embedding': [bad, 1.0, 0.0, 0.0],
                },
              ],
            },
            inputs: const ['single'],
          );
        }

        // 维度不符（与 outputDimension 不符，以及批内不同条目维度不一致）
        await expectRejected(
          {
            'data': [
              {
                'index': 0,
                'embedding': [1.0, 0.0, 0.0],
              },
            ],
          },
          inputs: const ['single'],
          outputDimension: 4,
        );
        await expectRejected({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'index': 1,
              'embedding': [0.0, 1.0, 0.0],
            },
          ],
        }, outputDimension: null);

        // 端到端验证：回填收到异常批响应时整批拒绝、绝不落库。
        await configureEmbedding(
          profile: openaiProfile,
          modelId: 'text-embedding-3-small',
          outputDimension: 4,
        );
        final entry1 = await memories.add(content: '测试条目甲：异常批次不得落库');
        final entry2 = await memories.add(content: '测试条目乙：异常批次不得落库');
        final badDio = _dioWithDirectData(
          (_) => {
            'data': [
              {
                'index': 0,
                'embedding': [1.0, 0.0, 0.0, 0.0],
              },
              {
                'index': 0,
                'embedding': [0.0, 1.0, 0.0, 0.0],
              },
            ],
          },
        );
        final embeddingService = makeEmbeddingService(
          adapterBackedFactory(badDio),
        );
        addTearDown(embeddingService.dispose);

        final backfill = await embeddingService.backfillMissingEmbeddings();
        expect(backfill.updated, 0);
        expect(backfill.failed, 2);
        expect(
          backfill.fallbackReason,
          MemoryVectorFallbackReason.invalidVector,
        );
        expect((await memories.getById(entry1.id))!.embedding, isNull);
        expect((await memories.getById(entry2.id))!.embedding, isNull);
      },
    );

    test('Google Generative AI 单条走 embedContent、多条走 batchEmbedContents 并正确映射 taskType', () async {
      final adapter = _MockEmbeddingHttpAdapter((req, _) async {
        if (req.uri.path.endsWith(':embedContent')) {
          return _jsonBody({
            'embedding': {
              'values': [0.6, 0.8, 0.0, 0.0],
            },
          });
        }
        return _jsonBody({
          'embeddings': [
            {
              'values': [1.0, 0.0, 0.0, 0.0],
            },
            {
              'values': [0.0, 1.0, 0.0, 0.0],
            },
          ],
        });
      });

      final provider = GoogleEmbeddingProvider(
        profile: googleProfile,
        apiKey: 'AIza-google-secret',
        dio: _dioWithAdapter(adapter),
      );

      // 单条查询 -> embedContent + RETRIEVAL_QUERY
      final singleQuery = await provider.embed(
        const EmbeddingRequest(
          modelId: 'models/text-embedding-004',
          inputs: ['find coffee habit'],
          taskType: EmbeddingTaskType.query,
          outputDimension: 4,
        ),
      );
      expect(
        adapter.recorded.last.uri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/text-embedding-004:embedContent',
      );
      expect(
        adapter.recorded.last.headers['x-goog-api-key'],
        'AIza-google-secret',
      );
      expect(adapter.recorded.last.body?['model'], 'models/text-embedding-004');
      expect(adapter.recorded.last.body?['taskType'], 'RETRIEVAL_QUERY');
      expect(adapter.recorded.last.body?['outputDimensionality'], 4);
      expect(singleQuery.vectors, [
        [0.6, 0.8, 0.0, 0.0],
      ]);
      expect(singleQuery.modelKey, isNot(contains('AIza-google-secret')));

      // 单条文档 -> embedContent + RETRIEVAL_DOCUMENT
      await provider.embed(
        const EmbeddingRequest(
          modelId: 'text-embedding-004',
          inputs: ['doc content'],
          taskType: EmbeddingTaskType.document,
          outputDimension: 4,
        ),
      );
      expect(adapter.recorded.last.body?['taskType'], 'RETRIEVAL_DOCUMENT');

      // 多条文档 -> batchEmbedContents + RETRIEVAL_DOCUMENT
      final batchDoc = await provider.embed(
        const EmbeddingRequest(
          modelId: 'text-embedding-004',
          inputs: ['doc-1', 'doc-2'],
          taskType: EmbeddingTaskType.document,
          outputDimension: 4,
        ),
      );
      expect(
        adapter.recorded.last.uri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/text-embedding-004:batchEmbedContents',
      );
      final batchReqs = adapter.recorded.last.body?['requests'] as List;
      expect(batchReqs, hasLength(2));
      expect((batchReqs[0] as Map)['taskType'], 'RETRIEVAL_DOCUMENT');
      expect((batchReqs[1] as Map)['taskType'], 'RETRIEVAL_DOCUMENT');
      expect(batchDoc.vectors, [
        [1.0, 0.0, 0.0, 0.0],
        [0.0, 1.0, 0.0, 0.0],
      ]);

      // 多条查询 -> batchEmbedContents + RETRIEVAL_QUERY
      await provider.embed(
        const EmbeddingRequest(
          modelId: 'text-embedding-004',
          inputs: ['q-1', 'q-2'],
          taskType: EmbeddingTaskType.query,
          outputDimension: 4,
        ),
      );
      final queryBatchReqs = adapter.recorded.last.body?['requests'] as List;
      expect((queryBatchReqs[0] as Map)['taskType'], 'RETRIEVAL_QUERY');
      expect((queryBatchReqs[1] as Map)['taskType'], 'RETRIEVAL_QUERY');

      // 零向量/NaN 响应同样在 Google 协议被拦截
      final badGoogle = GoogleEmbeddingProvider(
        profile: googleProfile,
        apiKey: 'AIza-google-secret',
        dio: _dioWithDirectData(
          (_) => {
            'embedding': {
              'values': [double.nan, 1.0, 0.0, 0.0],
            },
          },
        ),
      );
      await expectLater(
        badGoogle.embed(
          const EmbeddingRequest(
            modelId: 'text-embedding-004',
            inputs: ['bad'],
            outputDimension: 4,
          ),
        ),
        throwsA(isA<ProviderError>()),
      );
    });

    test(
      'Anthropic 显式返回 UnsupportedEmbeddingProvider 与不支持协议错误，不隐式切协议',
      () async {
        final built = buildEmbeddingProvider(anthropicProfile, 'sk-ant-secret');
        expect(built, isA<UnsupportedEmbeddingProvider>());
        expect(built.isSupported, isFalse);
        expect(built.protocol, ApiProtocol.anthropicMessages);

        await expectLater(
          built.embed(
            const EmbeddingRequest(
              modelId: 'claude-sonnet-4',
              inputs: ['hello'],
            ),
          ),
          throwsA(
            isA<ProviderError>()
                .having(
                  (e) => e.category,
                  'category',
                  ProviderErrorCategory.invalidRequest,
                )
                .having((e) => e.message, 'message', contains('不支持向量接口')),
          ),
        );

        final embeddingService = makeEmbeddingService(buildEmbeddingProvider);
        addTearDown(embeddingService.dispose);
        final testRes = await embeddingService.testConnection(
          profile: anthropicProfile,
          modelId: 'claude-sonnet-4',
        );
        expect(testRes.ok, isFalse);
        expect(
          testRes.fallbackReason,
          MemoryVectorFallbackReason.unsupportedProtocol,
        );
      },
    );
  });

  group('2. 统一检索、混合评分、同空间校验与降级路径', () {
    test('纯语义命中（无共同关键词，余弦 >= 0.45）在 MemoryRetrievalService、LongTermMemorySource 与 read_memory 均生效', () async {
      final cfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final entry = await memories.add(
        content: '用户习惯每天早晨慢跑后冲泡手冲黑咖啡',
        category: MemoryCategory.preference,
      );
      expect(
        await memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: cfg.modelKey,
          now: currentClock,
        ),
        isTrue,
      );

      final adapter = _MockEmbeddingHttpAdapter((req, _) async {
        return _jsonBody({
          'data': [
            {
              'index': 0,
              'embedding': [0.92, 0.3919, 0.0, 0.0],
            },
          ],
        });
      });
      final embeddingService = makeEmbeddingService(
        adapterBackedFactory(_dioWithAdapter(adapter)),
      );
      addTearDown(embeddingService.dispose);
      final retrieval = MemoryRetrievalService(
        memories: memories,
        embeddingService: embeddingService,
      );

      // 1) MemoryRetrievalService.search 纯语义命中
      final searchRes = await retrieval.search(
        query: 'dawn workout energy beverage',
        scope: MemoryAccessScope.assistantProjectAndGlobal,
        policy: cfg.policy,
        globalSettings: cfg.global,
        assistantId: defaultAssistant.id,
        now: currentClock,
      );
      expect(searchRes.scoringPath, MemoryRetrievalScoringPath.hybridVectorFts);
      expect(searchRes.vectorFallbackReason, MemoryVectorFallbackReason.none);
      expect(searchRes.hits, hasLength(1));
      expect(searchRes.hits.first.entry.id, entry.id);
      expect(searchRes.hits.first.matchedByFts, isFalse);
      expect(searchRes.hits.first.lexicalScore, 0.0);
      expect(searchRes.hits.first.semanticScore, greaterThanOrEqualTo(0.45));

      // 2) LongTermMemorySource 主动召回命中，且远端仅发送 minimalUserQuery（不泄漏项目名）
      embeddingService.invalidateCacheAndCancelPending();
      adapter.reset();
      final source = LongTermMemorySource(
        memories,
        retrievalService: retrieval,
      );
      final sourceRes = await source.gatherDetailed(
        ContextGatherRequest(
          conversationId: 'conv-1',
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistant: defaultAssistant,
          projectId: 'proj-secret',
          projectName: 'SecretProjectAlpha',
          queryText: 'dawn workout energy beverage',
          retrievalQuery: 'dawn workout energy beverage SecretProjectAlpha',
          minimalUserQuery: 'dawn workout energy beverage',
          entities: const {'SecretProjectAlpha'},
          isOrdinaryQa: false,
          explicitRecallCue: false,
          now: currentClock,
        ),
      );
      expect(
        sourceRes.retrievalPath,
        MemoryRetrievalScoringPath.hybridVectorFts.name,
      );
      expect(
        sourceRes.vectorFallbackReason,
        MemoryVectorFallbackReason.none.name,
      );
      expect(
        sourceRes.candidates.any((c) => c.memoryEntryId == entry.id),
        isTrue,
      );
      expect(adapter.requestCount, 1);
      final sentInputs = adapter.recorded.single.body?['input'] as List;
      expect(sentInputs, ['dawn workout energy beverage']);
      expect(
        sentInputs.single.toString(),
        isNot(contains('SecretProjectAlpha')),
      );

      // 3) read_memory 工具复用同一检索服务纯语义命中
      embeddingService.invalidateCacheAndCancelPending();
      final readTool = MemoryTool(
        repository: memories,
        assistants: assistants,
        personalization: personalization,
        assistantId: defaultAssistant.id,
        scope: MemoryScope.assistantAndGlobal,
        sourceMessageId: 'msg-1',
        write: false,
        effectivePolicy: cfg.policy,
        retrievalService: retrieval,
      );
      final outcome = await readTool.execute(
        const {'query': 'dawn workout energy beverage'},
        toolCtx(),
        RunCancellation(),
      );
      expect(outcome.ok, isTrue);
      final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
      expect(
        decoded['retrievalPath'],
        MemoryRetrievalScoringPath.hybridVectorFts.name,
      );
      expect(
        decoded['vectorFallbackReason'],
        MemoryVectorFallbackReason.none.name,
      );
      expect(decoded['count'], 1);
      expect(((decoded['memories'] as List).single as Map)['id'], entry.id);

      // 4) Google 协议同样在 read_memory 下走 embedContent + RETRIEVAL_QUERY 纯语义命中
      final googleCfg = await configureEmbedding(
        profile: googleProfile,
        modelId: 'text-embedding-004',
        outputDimension: 4,
      );
      expect(
        await memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: googleCfg.modelKey,
          now: currentClock,
        ),
        isTrue,
      );
      final googleAdapter = _MockEmbeddingHttpAdapter(
        (req, _) async => _jsonBody({
          'embedding': {
            'values': [0.9, 0.4358, 0.0, 0.0],
          },
        }),
      );
      final googleEmb = makeEmbeddingService(
        adapterBackedFactory(_dioWithAdapter(googleAdapter)),
      );
      addTearDown(googleEmb.dispose);
      final googleReadTool = MemoryTool(
        repository: memories,
        assistants: assistants,
        personalization: personalization,
        assistantId: defaultAssistant.id,
        scope: MemoryScope.assistantAndGlobal,
        sourceMessageId: 'msg-2',
        write: false,
        effectivePolicy: googleCfg.policy,
        retrievalService: MemoryRetrievalService(
          memories: memories,
          embeddingService: googleEmb,
        ),
      );
      final googleOutcome = await googleReadTool.execute(
        const {'query': 'dawn workout energy beverage'},
        toolCtx(),
        RunCancellation(),
      );
      final googleDecoded =
          jsonDecode(googleOutcome.content) as Map<String, dynamic>;
      expect(
        googleDecoded['retrievalPath'],
        MemoryRetrievalScoringPath.hybridVectorFts.name,
      );
      expect(
        googleDecoded['vectorFallbackReason'],
        MemoryVectorFallbackReason.none.name,
      );
      expect(googleAdapter.requestCount, 1);
      expect(googleAdapter.recorded.single.uri.path, endsWith(':embedContent'));
      expect(
        googleAdapter.recorded.single.body?['taskType'],
        'RETRIEVAL_QUERY',
      );
    });

    test('降级原因完整覆盖：disabledBySetting / unconfigured / unauthorized（含旧 Dreaming 隔离）/ unsupportedProtocol / noIndexedEntries', () async {
      final adapter = _MockEmbeddingHttpAdapter(
        (_, _) async => _jsonBody({
          'data': [
            {
              'index': 0,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
          ],
        }),
      );
      final embeddingService = makeEmbeddingService(
        adapterBackedFactory(_dioWithAdapter(adapter)),
      );
      addTearDown(embeddingService.dispose);
      final retrieval = MemoryRetrievalService(
        memories: memories,
        embeddingService: embeddingService,
      );
      final source = LongTermMemorySource(
        memories,
        retrievalService: retrieval,
      );

      final entry = await memories.add(
        content: '项目数据库统一采用 SQLCipher 加密并保留审计日志',
      );
      final openaiKey = expectedModelKeyFor(
        openaiProfile,
        'text-embedding-3-small',
        outputDimension: 4,
      );

      Future<void> verifyAllThreePaths({
        required GlobalPersonalizationSettings global,
        required EffectiveContextPolicy policy,
        required MemoryVectorFallbackReason expectedReason,
      }) async {
        final beforeCount = adapter.requestCount;
        final sRes = await retrieval.search(
          query: 'SQLCipher 加密',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          policy: policy,
          globalSettings: global,
          assistantId: defaultAssistant.id,
          now: currentClock,
        );
        expect(sRes.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
        expect(sRes.vectorFallbackReason, expectedReason);
        expect(sRes.hits.any((h) => h.entry.id == entry.id), isTrue);

        final srcRes = await source.gatherDetailed(
          ContextGatherRequest(
            conversationId: 'conv-1',
            policy: policy,
            globalSettings: global,
            assistant: defaultAssistant,
            queryText: 'SQLCipher 加密',
            retrievalQuery: 'SQLCipher 加密',
            minimalUserQuery: 'SQLCipher 加密',
            entities: const {},
            isOrdinaryQa: false,
            explicitRecallCue: false,
            now: currentClock,
          ),
        );
        expect(
          srcRes.retrievalPath,
          MemoryRetrievalScoringPath.ftsAndLexical.name,
        );
        expect(srcRes.vectorFallbackReason, expectedReason.name);
        expect(
          srcRes.candidates.any((c) => c.memoryEntryId == entry.id),
          isTrue,
        );

        final readTool = MemoryTool(
          repository: memories,
          assistants: assistants,
          personalization: personalization,
          assistantId: defaultAssistant.id,
          scope: MemoryScope.assistantAndGlobal,
          sourceMessageId: 'msg-fallback',
          write: false,
          effectivePolicy: policy,
          retrievalService: retrieval,
        );
        final toolOut = await readTool.execute(
          const {'query': 'SQLCipher 加密'},
          toolCtx(),
          RunCancellation(),
        );
        final decoded = jsonDecode(toolOut.content) as Map<String, dynamic>;
        expect(
          decoded['retrievalPath'],
          MemoryRetrievalScoringPath.ftsAndLexical.name,
        );
        expect(decoded['vectorFallbackReason'], expectedReason.name);
        expect(decoded['count'], greaterThanOrEqualTo(1));
        expect(adapter.requestCount, beforeCount);
      }

      // 1) noIndexedEntries：已配置且已授权，但当前作用域无任何同空间有效向量 -> 零出站请求！
      final indexedReadyCfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      await verifyAllThreePaths(
        global: indexedReadyCfg.global,
        policy: indexedReadyCfg.policy,
        expectedReason: MemoryVectorFallbackReason.noIndexedEntries,
      );

      // 给条目写入有效向量，后续场景检验其他降级路径不会误发请求。
      expect(
        await memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: openaiKey,
          now: currentClock,
        ),
        isTrue,
      );

      // 2) disabledBySetting
      final disabledCfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
        semanticHybridEnabled: false,
      );
      await verifyAllThreePaths(
        global: disabledCfg.global,
        policy: disabledCfg.policy,
        expectedReason: MemoryVectorFallbackReason.disabledBySetting,
      );

      // 3) unconfigured（清空 memoryEmbedding 绑定）
      await settings.writeModelRouting(
        settings.readModelRouting().withBinding(
          ModelRoutingRole.memoryEmbedding,
          null,
        ),
      );
      final unconfiguredGlobal = await personalization.save(
        indexedReadyCfg.global,
      );
      final unconfiguredPolicy = resolveEffectiveContextPolicy(
        global: unconfiguredGlobal,
        assistantPolicy: defaultAssistant.contextPolicy,
      );
      await verifyAllThreePaths(
        global: unconfiguredGlobal,
        policy: unconfiguredPolicy,
        expectedReason: MemoryVectorFallbackReason.unconfigured,
      );

      // 4) unauthorized：重点验证旧 dreaming.allowCrossProvider == true 绝不授权向量外发！
      final unauthorizedCfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
        authorized: false,
        semanticHybridEnabled: true,
        dreamingAllowCrossProvider: true,
      );
      expect(unauthorizedCfg.global.dreaming.allowCrossProvider, isTrue);
      await verifyAllThreePaths(
        global: unauthorizedCfg.global,
        policy: unauthorizedCfg.policy,
        expectedReason: MemoryVectorFallbackReason.unauthorized,
      );

      // 4b) 仅授权 global 但当前检索包含 assistant 作用域 -> unauthorized 且零出站
      final narrowScopeCfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
        authorized: true,
        authorizedScopes: const {MemoryScopeType.global},
      );
      await verifyAllThreePaths(
        global: narrowScopeCfg.global,
        policy: narrowScopeCfg.policy,
        expectedReason: MemoryVectorFallbackReason.unauthorized,
      );

      // 5) unsupportedProtocol（Anthropic 不支持向量接口，真实走 UnsupportedEmbeddingProvider）
      final anthropicCfg = await configureEmbedding(
        profile: anthropicProfile,
        modelId: 'claude-sonnet-4',
        outputDimension: 4,
        authorized: true,
      );
      await verifyAllThreePaths(
        global: anthropicCfg.global,
        policy: anthropicCfg.policy,
        expectedReason: MemoryVectorFallbackReason.unsupportedProtocol,
      );
      expect(adapter.requestCount, 0);
    });

    test('维度不符、同维度不同模型键隔离与零向量/非有限数拦截：均不混算余弦并保留本地评分', () async {
      final cfgSmall = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final keySmall = cfgSmall.modelKey;
      final keyLarge = expectedModelKeyFor(
        openaiProfile,
        'text-embedding-3-large',
        outputDimension: 4,
      );
      expect(keySmall, isNot(equals(keyLarge)));

      // A：同为 4 维、向量与查询完全相同 [1,0,0,0]，但属于另一模型 keyLarge
      final otherModelSemantic = await memories.add(content: '另一向量模型写入的隐藏偏好条目');
      await memories.updateEmbeddingIfFresh(
        id: otherModelSemantic.id,
        expectedRevision: otherModelSemantic.revision,
        expectedContentHash: otherModelSemantic.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0, 0.0],
        modelKey: keyLarge,
        now: currentClock,
      );

      // B：带关键词 SQLCipher，同样只有 keyLarge 的 4 维向量
      final otherModelLexical = await memories.add(
        content: '本地关键条目：SQLCipher 密钥轮换策略',
      );
      await memories.updateEmbeddingIfFresh(
        id: otherModelLexical.id,
        expectedRevision: otherModelLexical.revision,
        expectedContentHash: otherModelLexical.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0, 0.0],
        modelKey: keyLarge,
        now: currentClock,
      );

      // C：属于 keySmall 但维度错误（3 维）
      final wrongDimEntry = await memories.add(
        content: '维度不符条目：SQLCipher 兼容说明',
      );
      await memories.updateEmbeddingIfFresh(
        id: wrongDimEntry.id,
        expectedRevision: wrongDimEntry.revision,
        expectedContentHash: wrongDimEntry.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0],
        modelKey: keySmall,
        now: currentClock,
      );

      var remoteCalls = 0;
      List<double> remoteVector = const [1.0, 0.0, 0.0, 0.0];
      final badAndGoodDio = _dioWithDirectData((_) {
        remoteCalls++;
        return {
          'data': [
            {'index': 0, 'embedding': remoteVector},
          ],
        };
      });
      final embeddingService = makeEmbeddingService(
        adapterBackedFactory(badAndGoodDio),
      );
      addTearDown(embeddingService.dispose);
      final retrieval = MemoryRetrievalService(
        memories: memories,
        embeddingService: embeddingService,
      );

      // 1) 当前仅有 keyLarge(4维) 与 keySmall(3维) 条目，均不满足 keySmall(4维) -> 零出站 + 本地命中
      final isolatedNoIdx = await retrieval.search(
        query: 'SQLCipher',
        scope: MemoryAccessScope.assistantProjectAndGlobal,
        policy: cfgSmall.policy,
        globalSettings: cfgSmall.global,
        assistantId: defaultAssistant.id,
        now: currentClock,
      );
      expect(remoteCalls, 0);
      expect(
        isolatedNoIdx.vectorFallbackReason,
        MemoryVectorFallbackReason.noIndexedEntries,
      );
      expect(
        isolatedNoIdx.hits.map((h) => h.entry.id),
        containsAll([otherModelLexical.id, wrongDimEntry.id]),
      );

      // 2) 添加一条 keySmall(4维) 正交锚点条目使远端查询得以执行，核验 keyLarge(4维) 与 3维条目仍被严格隔离
      final anchor = await memories.add(content: '同空间正交锚点条目');
      await memories.updateEmbeddingIfFresh(
        id: anchor.id,
        expectedRevision: anchor.revision,
        expectedContentHash: anchor.canonicalEmbeddingContentHash,
        vector: const [0.0, 0.0, 0.0, 1.0],
        modelKey: keySmall,
        now: currentClock,
      );

      remoteVector = const [1.0, 0.0, 0.0, 0.0];
      final isolatedHit = await retrieval.search(
        query: 'SQLCipher',
        scope: MemoryAccessScope.assistantProjectAndGlobal,
        policy: cfgSmall.policy,
        globalSettings: cfgSmall.global,
        assistantId: defaultAssistant.id,
        now: currentClock,
      );
      expect(remoteCalls, 1);
      // otherModelSemantic 虽然向量同为 [1,0,0,0] 且同为 4 维，但 modelKey 不同，绝不可纯语义命中！
      expect(
        isolatedHit.hits.any((h) => h.entry.id == otherModelSemantic.id),
        isFalse,
      );
      // otherModelLexical 与 wrongDimEntry 仅靠本地 FTS 命中，semanticScore 必须为 null。
      final lexHit = isolatedHit.hits.firstWhere(
        (h) => h.entry.id == otherModelLexical.id,
      );
      final dimHit = isolatedHit.hits.firstWhere(
        (h) => h.entry.id == wrongDimEntry.id,
      );
      expect(lexHit.semanticScore, isNull);
      expect(dimHit.semanticScore, isNull);

      // 3) 远端查询返回维度不符 / 零向量 / NaN / Infinity -> 均拦截为 invalidVector，保留本地命中且不入缓存
      for (final invalidVec in <List<double>>[
        const [1.0, 0.0, 0.0], // 3 维 != outputDimension 4
        const [0.0, 0.0, 0.0, 0.0], // 零向量
        [double.nan, 1.0, 0.0, 0.0], // NaN
        [double.infinity, 0.0, 0.0, 0.0], // Inf
      ]) {
        embeddingService.invalidateCacheAndCancelPending();
        remoteVector = invalidVec;
        final res = await retrieval.search(
          query: 'SQLCipher',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          policy: cfgSmall.policy,
          globalSettings: cfgSmall.global,
          assistantId: defaultAssistant.id,
          now: currentClock,
        );
        expect(res.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
        expect(
          res.vectorFallbackReason,
          MemoryVectorFallbackReason.invalidVector,
        );
        expect(res.hits.any((h) => h.entry.id == otherModelLexical.id), isTrue);
        expect(embeddingService.cachedQueryCount, 0);
      }
    });

    test('MemoryRepository.searchScored 与 findConflicts 统一校验模型键、维度与内容指纹，更新/合并同步失效旧向量', () async {
      final keyA = expectedModelKeyFor(
        openaiProfile,
        'text-embedding-3-small',
        outputDimension: 4,
      );
      final keyB = expectedModelKeyFor(
        openaiProfile,
        'text-embedding-3-large',
        outputDimension: 4,
      );

      final entry = await memories.add(
        content: '用户偏爱手冲耶加雪菲浅烘咖啡豆',
        topic: '饮品偏好',
      );
      expect(
        await memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: keyA,
          now: currentClock,
        ),
        isTrue,
      );

      // 1) 同模型键 + 同维度 + 匹配指纹：searchScored 与 findConflicts 均纯语义命中
      final sameSpaceHits = await memories.searchScored(
        'morning pour over roast',
        scope: MemoryAccessScope.assistantProjectAndGlobal,
        queryEmbedding: const [0.95, 0.3122, 0.0, 0.0],
        expectedEmbeddingModelKey: keyA,
        expectedEmbeddingDim: 4,
        now: currentClock,
      );
      expect(sameSpaceHits, hasLength(1));
      expect(sameSpaceHits.first.entry.id, entry.id);
      expect(sameSpaceHits.first.semanticScore, greaterThan(0.9));

      final sameSpaceConflicts = await memories.findConflicts(
        content: 'completely unrelated wording in english',
        scopeType: MemoryScopeType.global,
        threshold: 0.72,
        embedding: const [0.95, 0.3122, 0.0, 0.0],
        expectedEmbeddingModelKey: keyA,
        expectedEmbeddingDim: 4,
      );
      expect(sameSpaceConflicts, hasLength(1));
      expect(sameSpaceConflicts.first.entry.id, entry.id);
      expect(sameSpaceConflicts.first.similarity, greaterThan(0.9));

      // 2) 不同模型键（同 4 维）-> 均忽略向量
      expect(
        await memories.searchScored(
          'morning pour over roast',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          queryEmbedding: const [0.95, 0.3122, 0.0, 0.0],
          expectedEmbeddingModelKey: keyB,
          expectedEmbeddingDim: 4,
          now: currentClock,
        ),
        isEmpty,
      );
      expect(
        await memories.findConflicts(
          content: 'completely unrelated wording in english',
          scopeType: MemoryScopeType.global,
          threshold: 0.72,
          embedding: const [0.95, 0.3122, 0.0, 0.0],
          expectedEmbeddingModelKey: keyB,
          expectedEmbeddingDim: 4,
        ),
        isEmpty,
      );

      // 3) 维度不符或零/NaN 查询向量 -> 均安全忽略
      expect(
        await memories.searchScored(
          'morning pour over roast',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          queryEmbedding: const [1.0, 0.0, 0.0],
          expectedEmbeddingModelKey: keyA,
          expectedEmbeddingDim: 3,
          now: currentClock,
        ),
        isEmpty,
      );
      expect(
        await memories.findConflicts(
          content: 'completely unrelated wording in english',
          scopeType: MemoryScopeType.global,
          threshold: 0.72,
          embedding: [double.nan, 0.0, 0.0, 0.0],
          expectedEmbeddingModelKey: keyA,
          expectedEmbeddingDim: 4,
        ),
        isEmpty,
      );
      expect(
        await memories.findConflicts(
          content: 'completely unrelated wording in english',
          scopeType: MemoryScopeType.global,
          threshold: 0.72,
          embedding: const [0.0, 0.0, 0.0, 0.0],
          expectedEmbeddingModelKey: keyA,
          expectedEmbeddingDim: 4,
        ),
        isEmpty,
      );

      // 4) 内容指纹过期不匹配 -> 均拒绝使用陈旧向量
      await (db.update(
        db.memoryEntries,
      )..where((t) => t.id.equals(entry.id))).write(
        const MemoryEntriesCompanion(
          embeddingContentHash: Value('stale-content-hash-000000'),
        ),
      );
      expect(
        await memories.searchScored(
          'morning pour over roast',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          queryEmbedding: const [1.0, 0.0, 0.0, 0.0],
          expectedEmbeddingModelKey: keyA,
          expectedEmbeddingDim: 4,
          now: currentClock,
        ),
        isEmpty,
      );
      expect(
        await memories.findConflicts(
          content: 'completely unrelated wording in english',
          scopeType: MemoryScopeType.global,
          threshold: 0.72,
          embedding: const [1.0, 0.0, 0.0, 0.0],
          expectedEmbeddingModelKey: keyA,
          expectedEmbeddingDim: 4,
        ),
        isEmpty,
      );

      // 5) 正文修改与合并操作均自动清空旧向量，不沿用旧值
      final fresh = await memories.add(content: '旧正文：偏好浅烘手冲');
      await memories.updateEmbeddingIfFresh(
        id: fresh.id,
        expectedRevision: fresh.revision,
        expectedContentHash: fresh.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0, 0.0],
        modelKey: keyA,
        now: currentClock,
      );
      final edited = await memories.update(fresh.id, content: '新正文：改喝冷萃乌龙茶');
      expect(edited.embedding, isNull);
      expect(edited.embeddingModelKey, isNull);
      expect((await memories.getById(fresh.id))!.embedding, isNull);

      await memories.updateEmbeddingIfFresh(
        id: edited.id,
        expectedRevision: edited.revision,
        expectedContentHash: edited.canonicalEmbeddingContentHash,
        vector: const [0.0, 1.0, 0.0, 0.0],
        modelKey: keyA,
        now: currentClock,
      );
      final secondary = await memories.add(content: '补充：下午不喝含糖饮品');
      final merged = await memories.merge(
        targetId: edited.id,
        mergeIds: [secondary.id],
        mergedContent: '偏爱冷萃乌龙茶且下午不喝含糖饮品',
      );
      expect(merged.embedding, isNull);
      expect((await memories.getById(merged.id))!.embedding, isNull);
    });
  });

  group('3. 异步回填与迟到写回拒绝', () {
    test('正文 A 向量晚于正文更新为 B 返回时丢弃，且中途删除条目时同样丢弃不落库', () async {
      await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );

      // 场景 A：正文 A -> B
      final startedA = Completer<void>();
      final releaseA = Completer<List<double>>();
      final serviceA = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, _) async {
            if (!startedA.isCompleted) startedA.complete();
            final vec = await releaseA.future;
            return EmbeddingBatchResult(
              vectors: [vec],
              dimension: vec.length,
              modelKey: modelKey,
            );
          },
        ),
      );
      addTearDown(serviceA.dispose);

      final entryA = await memories.add(content: '正文 A：喜欢蓝色主题');
      final backfillFutureA = serviceA.backfillMissingEmbeddings();
      await startedA.future;

      final updatedB = await memories.update(
        entryA.id,
        content: '正文 B：改为素绢浅色主题',
      );
      expect(updatedB.revision, 2);

      releaseA.complete(const [1.0, 0.0, 0.0, 0.0]);
      final resA = await backfillFutureA;
      expect(resA.updated, 0);
      expect(resA.skipped, 1);

      final persistedA = (await memories.getById(entryA.id))!;
      expect(persistedA.content, '正文 B：改为素绢浅色主题');
      expect(persistedA.revision, 2);
      expect(persistedA.embedding, isNull);
      expect(persistedA.embeddingContentHash, isNull);

      // 场景 B：回填中途删除条目
      await memories.delete(entryA.id);
      final startedDel = Completer<void>();
      final releaseDel = Completer<List<double>>();
      final serviceDel = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, _) async {
            if (!startedDel.isCompleted) startedDel.complete();
            final vec = await releaseDel.future;
            return EmbeddingBatchResult(
              vectors: [vec],
              dimension: vec.length,
              modelKey: modelKey,
            );
          },
        ),
      );
      addTearDown(serviceDel.dispose);

      final entryDel = await memories.add(content: '即将被删除的记忆条目');
      final backfillFutureDel = serviceDel.backfillMissingEmbeddings();
      await startedDel.future;

      await memories.delete(entryDel.id);
      releaseDel.complete(const [0.0, 1.0, 0.0, 0.0]);
      final resDel = await backfillFutureDel;
      expect(resDel.updated, 0);
      expect(resDel.skipped, 1);
      expect(await memories.getById(entryDel.id), isNull);
    });

    test('切换向量模型递增 embeddingConfigVersion（即便再切回原模型）后，旧任务迟到结果仍被丢弃', () async {
      await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final initialRoutingVersion = settings
          .readModelRouting()
          .embeddingConfigVersion;

      final started = Completer<void>();
      final release = Completer<List<double>>();
      final service = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, _) async {
            if (!started.isCompleted) started.complete();
            final vec = await release.future;
            return EmbeddingBatchResult(
              vectors: [vec],
              dimension: vec.length,
              modelKey: modelKey,
            );
          },
        ),
      );
      addTearDown(service.dispose);

      final entry = await memories.add(content: '切换模型再切回原模型的迟到写回验证');
      final backfillFuture = service.backfillMissingEmbeddings();
      await started.future;

      // 切换至 M2 再切回原模型 M1：目标 modelId/profileId 相同，但 embeddingConfigVersion 已递增两次。
      final r1 = settings.readModelRouting().withBinding(
        ModelRoutingRole.memoryEmbedding,
        const ModelSelection(
          profileId: 'p-openai',
          modelId: 'text-embedding-3-large',
        ),
      );
      await settings.writeModelRouting(r1);
      final r2 = r1.withBinding(
        ModelRoutingRole.memoryEmbedding,
        const ModelSelection(
          profileId: 'p-openai',
          modelId: 'text-embedding-3-small',
        ),
      );
      await settings.writeModelRouting(r2);
      expect(r2.embeddingConfigVersion, initialRoutingVersion + 2);

      release.complete(const [1.0, 0.0, 0.0, 0.0]);
      final res = await backfillFuture;
      expect(res.updated, 0);
      expect(res.skipped, 1);
      expect((await memories.getById(entry.id))!.embedding, isNull);
    });

    test(
      '回填中途撤权调用 invalidateCacheAndCancelPending：取消在途请求、清缓存与队列且不落库',
      () async {
        final cfg = await configureEmbedding(
          profile: openaiProfile,
          modelId: 'text-embedding-3-small',
          outputDimension: 4,
        );
        // 先准备一条已索引条目以预热查询缓存，核验撤权一并清空缓存。
        final cachedAnchor = await memories.add(content: '已索引锚点条目');
        await memories.updateEmbeddingIfFresh(
          id: cachedAnchor.id,
          expectedRevision: cachedAnchor.revision,
          expectedContentHash: cachedAnchor.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: cfg.modelKey,
          now: currentClock,
        );

        final startedBackfill = Completer<void>();
        final releaseBackfill = Completer<void>();
        CancelToken? capturedToken;

        final service = makeEmbeddingService(
          (profile, _) => _ScriptedEmbeddingProvider(
            profile: profile,
            onEmbed: (req, modelKey, cancelToken) async {
              if (req.taskType == EmbeddingTaskType.query) {
                return EmbeddingBatchResult(
                  vectors: const [
                    [1.0, 0.0, 0.0, 0.0],
                  ],
                  dimension: 4,
                  modelKey: modelKey,
                );
              }
              capturedToken = cancelToken;
              if (!startedBackfill.isCompleted) startedBackfill.complete();
              await releaseBackfill.future;
              // 即便远端忽略 cancelToken 依然返回有效向量，写回门控仍必须拦截。
              return EmbeddingBatchResult(
                vectors: const [
                  [0.0, 1.0, 0.0, 0.0],
                ],
                dimension: 4,
                modelKey: modelKey,
              );
            },
          ),
        );
        addTearDown(service.dispose);

        // 预热 1 条查询缓存
        final qRes = await service.embedQueryForSearch(
          minimalQuery: '预热缓存查询',
          policy: cfg.policy,
          globalSettings: cfg.global,
          authorizedScopes: const {MemoryScopeType.global},
          now: currentClock,
        );
        expect(qRes.isUsable, isTrue);
        expect(service.cachedQueryCount, 1);

        final target = await memories.add(content: '回填中途即将被撤权的条目');
        final backfillFuture = service.backfillMissingEmbeddings();
        await startedBackfill.future;

        await personalization.save(
          cfg.global.copyWith(
            embeddingAuthorization: cfg.global.embeddingAuthorization.revoke(),
          ),
        );
        service.invalidateCacheAndCancelPending(reason: 'user_revoked');

        expect(capturedToken?.isCancelled, isTrue);
        expect(service.cachedQueryCount, 0);
        expect(service.pendingQueueLength, 0);

        releaseBackfill.complete();
        final res = await backfillFuture;
        expect(res.cancelled, isTrue);
        expect(res.updated, 0);
        expect((await memories.getById(target.id))!.embedding, isNull);
      },
    );

    test(
      '导入条目（MemorySourceType.imported）在未勾选 allowsBackfill 时绝不外发，授权后正常回填',
      () async {
        await configureEmbedding(
          profile: openaiProfile,
          modelId: 'text-embedding-3-small',
          outputDimension: 4,
          allowQuery: true,
          allowNew: true,
          allowBackfill: false,
        );

        var providerCalls = 0;
        final service = makeEmbeddingService(
          (profile, _) => _ScriptedEmbeddingProvider(
            profile: profile,
            onEmbed: (req, modelKey, _) async {
              providerCalls++;
              return EmbeddingBatchResult(
                vectors: [
                  for (var i = 0; i < req.inputs.length; i++)
                    const [0.6, 0.8, 0.0, 0.0],
                ],
                dimension: 4,
                modelKey: modelKey,
              );
            },
          ),
        );
        addTearDown(service.dispose);

        final imported = await memories.add(
          content: '外部导入的历史偏好：偏爱深色终端配色',
          sourceType: MemorySourceType.imported,
          actor: 'import',
        );

        // 即使经 enqueueEntry 入队或调用 backfillMissingEmbeddings，未勾历史回填授权前零外发。
        service.enqueueEntry(imported);
        final drainRes = await service.drainPendingQueue();
        expect(drainRes.updated, 0);
        expect(providerCalls, 0);

        final backfillBlocked = await service.backfillMissingEmbeddings();
        expect(
          backfillBlocked.fallbackReason,
          MemoryVectorFallbackReason.unauthorized,
        );
        expect(providerCalls, 0);
        expect((await memories.getById(imported.id))!.embedding, isNull);

        // 勾选历史回填授权后成功外发并写入向量。
        await configureEmbedding(
          profile: openaiProfile,
          modelId: 'text-embedding-3-small',
          outputDimension: 4,
          allowQuery: true,
          allowNew: true,
          allowBackfill: true,
        );
        final backfillAllowed = await service.backfillMissingEmbeddings();
        expect(providerCalls, 1);
        expect(backfillAllowed.updated, 1);
        expect((await memories.getById(imported.id))!.embedding, isNotNull);
      },
    );

    test('正常回填仅写向量列，绝不修改业务 revision、updatedAt、confirmedAt、摘要与变更日志', () async {
      final cfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final confirmedTime = DateTime(2026, 6, 10, 8, 30);
      final created = await memories.add(
        content: '用户偏好在代码评审中先列阻塞风险再给细枝末节',
        sourceType: MemorySourceType.userExplicit,
        confirmedAt: confirmedTime,
      );
      await memories.rebuildDeterministicSummary(
        scopeType: MemoryScopeType.global,
        now: currentClock,
      );
      final beforeSummary = await memories.getValidSummary(
        scopeType: MemoryScopeType.global,
        now: currentClock,
      );
      expect(beforeSummary, isNotNull);
      final beforeEntry = (await memories.getById(created.id))!;
      final beforeLogs = await memories.listChangeLogs();

      final service = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, _) async => EmbeddingBatchResult(
            vectors: const [
              [0.6, 0.8, 0.0, 0.0],
            ],
            dimension: 4,
            modelKey: modelKey,
          ),
        ),
      );
      addTearDown(service.dispose);

      currentClock = currentClock.add(const Duration(minutes: 10));
      final res = await service.backfillMissingEmbeddings();
      expect(res.updated, 1);
      expect(res.failed, 0);

      final afterEntry = (await memories.getById(created.id))!;
      expect(afterEntry.embedding, isNotNull);
      expect(afterEntry.embeddingModelKey, cfg.modelKey);
      expect(afterEntry.embeddingDim, 4);
      expect(
        afterEntry.embeddingContentHash,
        beforeEntry.canonicalEmbeddingContentHash,
      );
      expect(afterEntry.embeddingUpdatedAt, currentClock);

      // 业务字段、有效摘要与变更日志全部保持原样。
      expect(afterEntry.revision, beforeEntry.revision);
      expect(afterEntry.updatedAt, beforeEntry.updatedAt);
      expect(afterEntry.confirmedAt, beforeEntry.confirmedAt);
      expect(afterEntry.content, beforeEntry.content);

      final afterSummary = await memories.getValidSummary(
        scopeType: MemoryScopeType.global,
        now: currentClock,
      );
      expect(afterSummary, isNotNull);
      expect(afterSummary!.valid, isTrue);
      expect(afterSummary.version, beforeSummary!.version);
      expect(afterSummary.updatedAt, beforeSummary.updatedAt);

      final afterLogs = await memories.listChangeLogs();
      expect(
        afterLogs.map((l) => l.id).toList(),
        beforeLogs.map((l) => l.id).toList(),
      );
    });
  });

  group('4. 超时保护与只读预览 / 计量', () {
    test('向量延迟 > 600ms 时 ContextOrchestrator 仅放弃向量分支（timeout），本地 FTS/词元命中仍进入最终装配且迟到响应不入缓存', () async {
      final cfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final entry = await memories.add(
        content: '项目架构统一采用 Rust 原生核心库处理网络加密传输',
        category: MemoryCategory.project,
      );
      expect(
        await memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: const [1.0, 0.0, 0.0, 0.0],
          modelKey: cfg.modelKey,
          now: currentClock,
        ),
        isTrue,
      );

      CancelToken? capturedToken;
      final lateResponseSettled = Completer<void>();
      final service = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, cancelToken) async {
            capturedToken = cancelToken;
            try {
              await Future<void>.delayed(const Duration(milliseconds: 700));
              return EmbeddingBatchResult(
                vectors: const [
                  [1.0, 0.0, 0.0, 0.0],
                ],
                dimension: 4,
                modelKey: modelKey,
              );
            } finally {
              if (!lateResponseSettled.isCompleted) {
                lateResponseSettled.complete();
              }
            }
          },
        ),
      );
      addTearDown(service.dispose);

      final retrieval = MemoryRetrievalService(
        memories: memories,
        embeddingService: service,
      );
      final orchestrator = ContextOrchestrator(
        sources: [LongTermMemorySource(memories, retrievalService: retrieval)],
        sourceTimeout: const Duration(milliseconds: 600),
      );

      final snapshot = await orchestrator.assemble(
        conversationId: 'conv-timeout',
        policy: cfg.policy,
        globalSettings: cfg.global,
        assistant: defaultAssistant,
        currentInput: '请结合我们项目的 Rust 原生核心库加密传输方案给出下一步计划',
        effectiveInputWindow: 64000,
        availableRemainingTokens: 32000,
        now: currentClock,
      );

      // 外层 600ms 超时未被触发，仅向量分支超时降级，本地 FTS 命中稳定进入最终动态快照。
      expect(snapshot.diagnostics.sourceErrors, isEmpty);
      expect(
        snapshot.diagnostics.retrievalPath,
        MemoryRetrievalScoringPath.ftsAndLexical.name,
      );
      expect(
        snapshot.diagnostics.vectorFallbackReason,
        MemoryVectorFallbackReason.timeout.name,
      );
      expect(snapshot.dynamicMessage, isNotNull);
      expect(
        _resolvedText(snapshot.dynamicMessage),
        contains('Rust 原生核心库处理网络加密传输'),
      );
      expect(
        snapshot.diagnostics.selectedTraces.any(
          (t) => t.candidateId == 'memory:${entry.id}',
        ),
        isTrue,
      );

      // 等待迟到响应收口，确认已发送取消且迟到向量绝不填充查询缓存。
      await lateResponseSettled.future;
      await Future<void>.delayed(Duration.zero);
      expect(capturedToken?.isCancelled, isTrue);
      expect(service.cachedQueryCount, 0);
    });

    test('RetrievalExecutionIntent.preview 与 measureOnly 零出站、零入队、零写库，且支持未过期查询缓存只读命中', () async {
      final cfg = await configureEmbedding(
        profile: openaiProfile,
        modelId: 'text-embedding-3-small',
        outputDimension: 4,
      );
      final semanticEntry = await memories.add(
        content: '用户习惯每天早晨慢跑后冲泡手冲黑咖啡',
        category: MemoryCategory.preference,
      );
      final lexicalEntry = await memories.add(
        content: '项目代码评审强制要求提交可复现测试清单',
        category: MemoryCategory.project,
      );
      await memories.updateEmbeddingIfFresh(
        id: semanticEntry.id,
        expectedRevision: semanticEntry.revision,
        expectedContentHash: semanticEntry.canonicalEmbeddingContentHash,
        vector: const [1.0, 0.0, 0.0, 0.0],
        modelKey: cfg.modelKey,
        now: currentClock,
      );
      await memories.updateEmbeddingIfFresh(
        id: lexicalEntry.id,
        expectedRevision: lexicalEntry.revision,
        expectedContentHash: lexicalEntry.canonicalEmbeddingContentHash,
        vector: const [0.0, 1.0, 0.0, 0.0],
        modelKey: cfg.modelKey,
        now: currentClock,
      );
      await memories.rebuildDeterministicSummary(
        scopeType: MemoryScopeType.global,
        now: currentClock,
      );

      Future<Map<String, Object?>> captureDbSnapshot() async {
        final allEntries = await memories.listAll();
        final allSummaries = await memories.listSummaries();
        final allLogs = await memories.listChangeLogs();
        final allReqs = await db.select(db.modelRequests).get();
        return {
          'entries': [
            for (final e in allEntries)
              {
                'id': e.id,
                'content': e.content,
                'revision': e.revision,
                'updatedAt': e.updatedAt.toIso8601String(),
                'embeddingModelKey': e.embeddingModelKey,
                'embeddingUpdatedAt': e.embeddingUpdatedAt?.toIso8601String(),
              },
          ],
          'summaries': [
            for (final s in allSummaries)
              {
                'id': s.id,
                'version': s.version,
                'valid': s.valid,
                'updatedAt': s.updatedAt.toIso8601String(),
              },
          ],
          'logIds': [for (final l in allLogs) l.id],
          'requestCount': allReqs.length,
        };
      }

      var providerCalls = 0;
      final service = makeEmbeddingService(
        (profile, _) => _ScriptedEmbeddingProvider(
          profile: profile,
          onEmbed: (req, modelKey, _) async {
            providerCalls++;
            return EmbeddingBatchResult(
              vectors: const [
                [0.96, 0.28, 0.0, 0.0],
              ],
              dimension: 4,
              modelKey: modelKey,
            );
          },
        ),
      );
      addTearDown(service.dispose);

      final retrieval = MemoryRetrievalService(
        memories: memories,
        embeddingService: service,
      );
      final orchestrator = ContextOrchestrator(
        sources: [LongTermMemorySource(memories, retrievalService: retrieval)],
      );

      final snapshotBefore = await captureDbSnapshot();

      // 1) 冷缓存下 preview 与 measureOnly：零出站、零入队、零建缓存、零写库，本地 FTS 仍可预览
      for (final intent in const [
        RetrievalExecutionIntent.preview,
        RetrievalExecutionIntent.measureOnly,
      ]) {
        final searchLex = await retrieval.search(
          query: '代码评审 测试清单',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistantId: defaultAssistant.id,
          intent: intent,
          now: currentClock,
        );
        expect(searchLex.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
        expect(
          searchLex.vectorFallbackReason,
          MemoryVectorFallbackReason.previewLocalOnly,
        );
        expect(searchLex.usedVectorCache, isFalse);
        expect(
          searchLex.hits.any((h) => h.entry.id == lexicalEntry.id),
          isTrue,
        );

        final assembled = await orchestrator.assemble(
          conversationId: 'conv-ro',
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistant: defaultAssistant,
          currentInput: 'dawn workout energy beverage',
          effectiveInputWindow: 64000,
          availableRemainingTokens: 32000,
          executionIntent: intent,
          now: currentClock,
        );
        expect(assembled.diagnostics.isLocalEstimate, isTrue);
        expect(
          assembled.diagnostics.vectorFallbackReason,
          MemoryVectorFallbackReason.previewLocalOnly.name,
        );
        expect(assembled.diagnostics.cacheHits, 0);
      }

      expect(providerCalls, 0);
      expect(service.pendingQueueLength, 0);
      expect(service.cachedQueryCount, 0);
      expect(await captureDbSnapshot(), snapshotBefore);

      // 2) 执行一次 actualSend 填充未过期查询缓存（请求计数 -> 1）
      final liveAssembled = await orchestrator.assemble(
        conversationId: 'conv-ro',
        policy: cfg.policy,
        globalSettings: cfg.global,
        assistant: defaultAssistant,
        currentInput: 'dawn workout energy beverage',
        effectiveInputWindow: 64000,
        availableRemainingTokens: 32000,
        executionIntent: RetrievalExecutionIntent.actualSend,
        now: currentClock,
      );
      expect(providerCalls, 1);
      expect(service.cachedQueryCount, 1);
      expect(
        liveAssembled.diagnostics.retrievalPath,
        MemoryRetrievalScoringPath.hybridVectorFts.name,
      );
      expect(_resolvedText(liveAssembled.dynamicMessage), contains('手冲黑咖啡'));

      final snapshotAfterWarm = await captureDbSnapshot();

      // 3) 缓存未过期（+5 分钟）时 preview 与 measureOnly 只读命中缓存，零新增出站、零写库
      currentClock = currentClock.add(const Duration(minutes: 5));
      for (final intent in const [
        RetrievalExecutionIntent.preview,
        RetrievalExecutionIntent.measureOnly,
      ]) {
        final cachedSearch = await retrieval.search(
          query: 'dawn workout energy beverage',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistantId: defaultAssistant.id,
          intent: intent,
          now: currentClock,
        );
        expect(
          cachedSearch.scoringPath,
          MemoryRetrievalScoringPath.hybridVectorFts,
        );
        expect(
          cachedSearch.vectorFallbackReason,
          MemoryVectorFallbackReason.none,
        );
        expect(cachedSearch.usedVectorCache, isTrue);
        expect(
          cachedSearch.hits.any((h) => h.entry.id == semanticEntry.id),
          isTrue,
        );

        final cachedAssembled = await orchestrator.assemble(
          conversationId: 'conv-ro',
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistant: defaultAssistant,
          currentInput: 'dawn workout energy beverage',
          effectiveInputWindow: 64000,
          availableRemainingTokens: 32000,
          executionIntent: intent,
          now: currentClock,
        );
        expect(cachedAssembled.diagnostics.cacheHits, 1);
        expect(cachedAssembled.diagnostics.isLocalEstimate, isTrue);
        expect(
          _resolvedText(cachedAssembled.dynamicMessage),
          contains('手冲黑咖啡'),
        );
      }
      expect(providerCalls, 1);
      expect(service.pendingQueueLength, 0);
      expect(await captureDbSnapshot(), snapshotAfterWarm);

      // 4) 缓存过期（+20 分钟 > 15 分钟 TTL）后 preview 与 measureOnly 仍零出站且不改写缓存表
      currentClock = currentClock.add(const Duration(minutes: 20));
      for (final intent in const [
        RetrievalExecutionIntent.preview,
        RetrievalExecutionIntent.measureOnly,
      ]) {
        final expiredSearch = await retrieval.search(
          query: 'dawn workout energy beverage',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          policy: cfg.policy,
          globalSettings: cfg.global,
          assistantId: defaultAssistant.id,
          intent: intent,
          now: currentClock,
        );
        expect(
          expiredSearch.scoringPath,
          MemoryRetrievalScoringPath.ftsAndLexical,
        );
        expect(
          expiredSearch.vectorFallbackReason,
          MemoryVectorFallbackReason.previewLocalOnly,
        );
        expect(expiredSearch.usedVectorCache, isFalse);
      }
      expect(providerCalls, 1);
      expect(service.pendingQueueLength, 0);
      expect(service.cachedQueryCount, 1);
      expect(await captureDbSnapshot(), snapshotAfterWarm);
    });
  });
}
