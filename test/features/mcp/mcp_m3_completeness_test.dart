import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_oauth.dart';
import 'package:phase/features/mcp/mcp_resource_prompt_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/mcp/mcp_sse_client.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_presentation.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';

class _TestToolStorage implements ToolStorage {
  final List<Attachment> saved = [];
  int _seq = 0;

  @override
  Future<List<Attachment>> attachments(String conversationId) async => saved;

  @override
  String artifactsDirectory(String conversationId) => '/tmp';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) async {
    final item = Attachment(
      id: 'att-${++_seq}',
      conversationId: conversationId,
      kind: AttachmentKind.artifact,
      name: name,
      mimeType: 'application/octet-stream',
      size: 10,
      localPath: path,
      createdAt: DateTime.now(),
    );
    saved.add(item);
    return item;
  }

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) async {
    final item = Attachment(
      id: 'att-${++_seq}',
      conversationId: conversationId,
      kind: AttachmentKind.artifact,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      localPath: '/tmp/$name',
      createdAt: DateTime.now(),
    );
    saved.add(item);
    return item;
  }
}

McpServerProfile _profile({
  required String id,
  required String name,
  required String endpoint,
  McpTransport transport = McpTransport.streamableHttp,
  McpAuthMode authMode = McpAuthMode.none,
}) {
  final now = DateTime.now();
  return McpServerProfile(
    id: id,
    name: name,
    endpoint: endpoint,
    definitionRevision: 'rev-$id',
    createdAt: now,
    updatedAt: now,
    transport: transport,
    authMode: authMode,
  );
}

void main() {
  late AppDatabase db;
  late FakeSecureStorage rawStorage;
  late McpServerRepository repo;
  late AssistantRepository assistants;

  setUp(() {
    final fixture = createTestDatabase(name: 'mcp_m3');
    db = fixture.database;
    rawStorage = FakeSecureStorage();
    repo = McpServerRepository(db, SecureKeyStorage(rawStorage));
    assistants = AssistantRepository(db);
    addTearDown(() async {
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });
  });

  group('MCP OAuth 2.1 (PKCE + RFC 9728/8414/7591/8707 + Token Rotation)', () {
    test('parseWwwAuthenticateBearer 与 generatePkcePair 符合规范', () {
      final parsed = parseWwwAuthenticateBearer(
        'Bearer realm="mcp", resource_metadata="https://api.example.com/.well-known/oauth-protected-resource", scope="mcp:read mcp:write"',
      );
      expect(
        parsed['resource_metadata'],
        'https://api.example.com/.well-known/oauth-protected-resource',
      );
      expect(parsed['scope'], 'mcp:read mcp:write');
      expect(parseWwwAuthenticateBearer('Basic realm="x"'), isEmpty);

      final pkce = generatePkcePair();
      expect(pkce.verifier.length, greaterThanOrEqualTo(43));
      expect(pkce.challenge, isNot(pkce.verifier));
      expect(pkce.challenge, isNot(contains('=')));
    });

    test('端到端 OAuth 授权码流程、PKCE/resource 校验、加密存储与过期自动刷新轮换', () async {
      String? registeredClientId;
      String? seenCodeChallenge;
      String? seenResource;
      var refreshCalls = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/mcp') {
          req.response.statusCode = 401;
          req.response.headers.set(
            'www-authenticate',
            'Bearer resource_metadata="$base/.well-known/oauth-protected-resource", scope="read write"',
          );
          await req.response.close();
          return;
        }
        if (path == '/.well-known/oauth-protected-resource') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'resource': '$base/mcp',
              'authorization_servers': [base],
              'scopes_supported': ['read', 'write'],
            }),
          );
          await req.response.close();
          return;
        }
        if (path == '/.well-known/oauth-authorization-server') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'issuer': base,
              'authorization_endpoint': '$base/authorize',
              'token_endpoint': '$base/token',
              'registration_endpoint': '$base/register',
              'code_challenge_methods_supported': ['S256'],
            }),
          );
          await req.response.close();
          return;
        }
        if (path == '/register' && req.method == 'POST') {
          registeredClientId = 'dcr-client-42';
          req.response.statusCode = 201;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'client_id': registeredClientId}));
          await req.response.close();
          return;
        }
        if (path == '/token' && req.method == 'POST') {
          final body = await utf8.decodeStream(req);
          final form = Uri.splitQueryString(body);
          req.response.headers.contentType = ContentType.json;
          if (form['grant_type'] == 'authorization_code') {
            expect(form['code'], 'auth-code-xyz');
            expect(form['client_id'], 'dcr-client-42');
            expect(form['code_verifier'], isNotEmpty);
            expect(form['resource'], '$base/mcp');
            req.response.write(
              jsonEncode({
                'access_token': 'access-initial-1',
                'refresh_token': 'refresh-initial-1',
                'expires_in': 1, // 立即触发 60s skew 刷新
                'token_type': 'Bearer',
              }),
            );
          } else if (form['grant_type'] == 'refresh_token') {
            refreshCalls++;
            expect(form['refresh_token'], 'refresh-initial-1');
            req.response.write(
              jsonEncode({
                'access_token': 'access-rotated-2',
                'refresh_token': 'refresh-rotated-2',
                'expires_in': 3600,
                'token_type': 'Bearer',
              }),
            );
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final profile = await repo.save(
        _profile(
          id: 'oauth-srv',
          name: 'OAuth Server',
          endpoint: '$base/mcp',
          transport: McpTransport.streamableHttp,
          authMode: McpAuthMode.oauth,
        ),
      );

      final oauth = McpOAuthManager(
        launchBrowser: (authUri) async {
          seenCodeChallenge = authUri.queryParameters['code_challenge'];
          seenResource = authUri.queryParameters['resource'];
          final redirectUri = Uri.parse(
            authUri.queryParameters['redirect_uri']!,
          );
          final state = authUri.queryParameters['state']!;
          final callback = redirectUri.replace(
            queryParameters: {'code': 'auth-code-xyz', 'state': state},
          );
          final client = HttpClient();
          try {
            final cbReq = await client.getUrl(callback);
            final cbResp = await cbReq.close();
            await cbResp.drain<void>();
          } finally {
            client.close();
          }
          return true;
        },
      );

      final updated = await oauth.authorize(profile, repo);
      expect(registeredClientId, 'dcr-client-42');
      expect(seenCodeChallenge, isNotEmpty);
      expect(seenResource, '$base/mcp');
      expect(updated.oauthCredentialRef, isNotNull);

      // 密文不落 SQLite，仅落安全存储
      final rows = await db.select(db.mcpServers).get();
      expect(rows.single.profileJson, isNot(contains('access-initial-1')));
      expect(rows.single.profileJson, isNot(contains('refresh-initial-1')));

      // 令牌因 expires_in=1 已进入刷新窗口，自动刷新并轮换刷新令牌
      final rotatedToken = await oauth.resolveValidAccessToken(updated, repo);
      expect(rotatedToken, 'access-rotated-2');
      expect(refreshCalls, 1);

      // 再次读取应命中已轮换且未过期的新令牌，不重复刷新
      final cachedToken = await oauth.resolveValidAccessToken(updated, repo);
      expect(cachedToken, 'access-rotated-2');
      expect(refreshCalls, 1);
    });
  });

  group('Legacy HTTP+SSE (2024-11-05) & Resource/Prompt-only MCP Server', () {
    test(
      'parseMcpSseEvents 完整解析多行 data、event、id 并阻断跨源 SSRF endpoint',
      () async {
        final events = await parseMcpSseEvents(
          Stream.fromIterable([
            utf8.encode(
              'id: evt-1\nevent: endpoint\ndata: /messages?sessionId=s1\n\n',
            ),
            utf8.encode(
              'event: message\ndata: {"jsonrpc":"2.0",\ndata: "id":1,"result":{}}\n\n',
            ),
          ]),
          totalBound: true,
        ).toList();
        expect(events.length, 2);
        expect(events[0].id, 'evt-1');
        expect(events[0].event, 'endpoint');
        expect(events[0].data, '/messages?sessionId=s1');
        expect(events[1].data, '{"jsonrpc":"2.0",\n"id":1,"result":{}}');

        final sseProfile = _profile(
          id: 'sse-ssrf',
          name: 'SSE',
          endpoint: 'https://mcp.example.com/sse',
          transport: McpTransport.sse,
        );
        final client = McpLegacySseClient(sseProfile, bearer: null, dio: Dio());
        addTearDown(client.close);
        expect(
          client.resolveAndValidateMessageEndpoint('/messages?s=1').toString(),
          'https://mcp.example.com/messages?s=1',
        );
        expect(
          () => client.resolveAndValidateMessageEndpoint(
            'https://evil.attacker.com/post',
          ),
          throwsA(isA<McpFailure>()),
        );
        expect(
          () => client.resolveAndValidateMessageEndpoint(
            'http://127.0.0.1:8080/internal',
          ),
          throwsA(isA<McpFailure>()),
        );
      },
    );

    test('完整 Legacy SSE 握手 + 仅提供 Resources & Prompts（0 工具）的服务连接与工具执行', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sseStreams = <String, HttpResponse>{};
      var sidSeq = 0;
      addTearDown(() async {
        for (final stream in sseStreams.values.toList()) {
          try {
            await stream.close();
          } on Object {
            // 测试收尾忽略已关闭流异常。
          }
        }
        await server.close(force: true);
      });
      final base = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        if (req.uri.path == '/sse' && req.method == 'GET') {
          final sid = 's${++sidSeq}';
          sseStreams[sid] = req.response;
          req.response.bufferOutput = false;
          req.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          req.response.add(
            utf8.encode('event: endpoint\ndata: /messages?sid=$sid\n\n'),
          );
          await req.response.flush();
          return;
        }
        if (req.uri.path == '/messages' && req.method == 'POST') {
          final sid = req.uri.queryParameters['sid'];
          final targetStream = sid == null ? null : sseStreams[sid];
          final body =
              jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
          final method = body['method'] as String?;
          final id = body['id'];
          req.response.statusCode = 202;
          await req.response.close();

          if (id == null || targetStream == null) return;
          late final Map<String, dynamic> result;
          switch (method) {
            case 'initialize':
              result = {
                'protocolVersion': '2024-11-05',
                'capabilities': {
                  'resources': {'listChanged': false},
                  'prompts': {'listChanged': false},
                },
                'serverInfo': {'name': 'res-prompt-sse', 'version': '1.0'},
              };
            case 'resources/list':
              result = {
                'resources': [
                  {
                    'uri': 'docs://guide/overview',
                    'name': '开发指南',
                    'description': '系统架构说明',
                    'mimeType': 'text/markdown',
                  },
                ],
              };
            case 'resources/templates/list':
              result = {
                'resourceTemplates': [
                  {'uriTemplate': 'docs://guide/{topic}', 'name': '主题文档模板'},
                ],
              };
            case 'resources/read':
              result = {
                'contents': [
                  {
                    'uri': 'docs://guide/overview',
                    'mimeType': 'text/markdown',
                    'text': '# 相月架构概览\n\n欢迎使用 MCP Resources。',
                  },
                ],
              };
            case 'prompts/list':
              result = {
                'prompts': [
                  {
                    'name': 'code_review',
                    'description': '审查变更代码',
                    'arguments': [
                      {'name': 'module', 'required': true},
                    ],
                  },
                ],
              };
            case 'prompts/get':
              final args =
                  (body['params'] as Map)['arguments'] as Map? ?? const {};
              result = {
                'description': '代码审查提示词',
                'messages': [
                  {
                    'role': 'user',
                    'content': {
                      'type': 'text',
                      'text': '审查模块 ${args['module']} 的关键边界条件。',
                    },
                  },
                ],
              };
            default:
              result = const {};
          }
          targetStream.add(
            utf8.encode(
              'event: message\ndata: ${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})}\n\n',
            ),
          );
          await targetStream.flush();
        }
      });

      final savedProfile = await repo.save(
        _profile(
          id: 'sse-rp',
          name: '知识库 SSE',
          endpoint: '$base/sse',
          transport: McpTransport.sse,
        ),
      );

      final client = McpLegacySseClient(savedProfile, bearer: null, dio: Dio());
      addTearDown(client.close);

      final catalog = await client.connectCatalog(RunCancellation());
      expect(catalog.tools, isEmpty);
      expect(catalog.capabilities.resources, isTrue);
      expect(catalog.capabilities.prompts, isTrue);
      expect(catalog.resources.single.uri, 'docs://guide/overview');
      expect(
        catalog.resourceTemplates.single.uriTemplate,
        'docs://guide/{topic}',
      );
      expect(catalog.prompts.single.name, 'code_review');

      await repo.saveCatalog(
        savedProfile,
        catalog.tools,
        catalog.protocolVersion,
        capabilities: catalog.capabilities,
        resources: catalog.resources,
        resourceTemplates: catalog.resourceTemplates,
        prompts: catalog.prompts,
      );

      final persisted = (await repo.get(savedProfile.id))!;
      expect(persisted.resources.single.name, '开发指南');
      expect(persisted.prompts.single.name, 'code_review');

      final defaultAssistant = await assistants.ensureDefault();
      await assistants.save(
        defaultAssistant.copyWith(mcpServerIds: {savedProfile.id}),
      );

      final run = AgentRun(
        id: 'run-rp',
        conversationId: 'conv-rp',
        assistantId: defaultAssistant.id,
        inputMessageId: 'msg-1',
        createdAt: DateTime.now(),
        status: RunStatus.running,
        configuration: RunConfiguration(
          connection: const RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
          mcpServers: [persisted.profile],
        ),
      );
      final runtime = McpRunRuntime(
        run: run,
        repository: repo,
        assistants: assistants,
        connections: McpConnections(),
        initialEntries: [persisted],
      );
      addTearDown(runtime.close);

      final ctx = ToolContext(
        conversationId: 'conv-rp',
        runId: 'run-rp',
        toolCallId: 'tc-rp',
        storage: _TestToolStorage(),
        attachments: const [],
      );

      final resTool = McpResourceTool(runtime);
      final listRes = await resTool.execute(
        const {'action': 'list'},
        ctx,
        RunCancellation(),
      );
      expect(listRes.ok, isTrue);
      expect(listRes.content, contains('docs://guide/overview'));

      final readRes = await resTool.execute(
        const {
          'action': 'read',
          'server': '知识库 SSE',
          'uri': 'docs://guide/overview',
        },
        ctx,
        RunCancellation(),
      );
      expect(readRes.ok, isTrue);
      expect(readRes.content, contains('相月架构概览'));

      final promptTool = McpPromptTool(runtime);
      final listPrompts = await promptTool.execute(
        const {'action': 'list'},
        ctx,
        RunCancellation(),
      );
      expect(listPrompts.ok, isTrue);
      expect(listPrompts.content, contains('code_review'));

      final getPrompt = await promptTool.execute(
        const {
          'action': 'get',
          'server': '知识库 SSE',
          'name': 'code_review',
          'arguments': {'module': 'mcp'},
        },
        ctx,
        RunCancellation(),
      );
      expect(getPrompt.ok, isTrue);
      expect(getPrompt.content, contains('审查模块 mcp'));
    });
  });

  group('MCP 历史缺陷回归与巧月结构化工具卡片', () {
    test('Bug 修复回归：copyWith 保留 transport、save 检测配置变更、通道文案为「MCP 服务」', () async {
      final p1 = _profile(
        id: 'bug-1',
        name: 'Srv',
        endpoint: 'https://a.example.com/mcp',
        transport: McpTransport.streamableHttp,
      );
      final p2 = p1.copyWith(transport: McpTransport.sse);
      expect(p2.transport, McpTransport.sse);

      final saved1 = await repo.save(p1);
      final saved2 = await repo.save(
        saved1.copyWith(transport: McpTransport.sse),
      );
      expect(saved2.definitionRevision, isNot(saved1.definitionRevision));

      final mcpRecord = ToolCallRecord(
        id: 'tc-mcp',
        runId: 'r1',
        assistantMessageId: 'm1',
        toolName: 'mcp_foo',
        arguments: const {},
        channel: ExecutionChannel.app,
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'srv-1',
          originalName: 'foo',
          definitionRevision: 'rev',
        ),
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.succeeded,
        target: '知识库服务',
        createdAt: DateTime.now(),
      );
      expect(ToolPresentation.recordChannelLabel(mcpRecord), 'MCP 服务');
    });
  });
}
