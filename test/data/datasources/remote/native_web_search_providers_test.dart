import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/remote/web_request_scope.dart';
import 'package:phase/data/datasources/remote/web_search/codex_search_provider.dart';
import 'package:phase/data/datasources/remote/web_search/deepseek_api_search_provider.dart';
import 'package:phase/data/datasources/remote/web_search/deepseek_search_provider.dart';
import 'package:phase/data/datasources/remote/web_search/web_http_client.dart';
import 'package:phase/data/models/native_search_config.dart';
import 'package:phase/data/models/web_search_settings.dart';

class _FakeWebHttpClient implements WebHttpClient {
  _FakeWebHttpClient(this.handler);

  final Future<Map<String, dynamic>> Function(
    Uri uri,
    String method,
    Map<String, String> headers,
    Map<String, dynamic>? body,
  )
  handler;

  @override
  Future<Map<String, dynamic>> json(
    Uri uri,
    WebRequestScope scope, {
    String method = 'POST',
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
  }) => handler(uri, method, headers, body);

  @override
  Future<String> text(
    Uri uri,
    WebRequestScope scope, {
    String method = 'GET',
    Map<String, String> headers = const {},
    Object? body,
  }) => throw UnimplementedError();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  WebRequestScope newScope() =>
      WebRequestScope(timeout: const Duration(seconds: 10));

  group('DeepseekApiSearchProvider', () {
    test('deriveDeepseekSearchApiBaseUrl 从任意路径归一到 {origin}/v1/tools', () {
      expect(
        deriveDeepseekSearchApiBaseUrl('https://api.deepseek.com/v1'),
        'https://api.deepseek.com/v1/tools',
      );
      expect(
        deriveDeepseekSearchApiBaseUrl(
          'https://relay.example.com:8443/anthropic/v1',
        ),
        'https://relay.example.com:8443/v1/tools',
      );
    });

    test('发送 POST /search 并解析结构化来源；缺失 URL 或鉴权失败明确报错', () async {
      final client = _FakeWebHttpClient((uri, method, headers, body) async {
        expect(method, 'POST');
        expect(uri.toString(), 'https://api.deepseek.com/v1/tools/search');
        expect(headers['Authorization'], 'Bearer ds-secret');
        expect(body?['query'], 'flutter release');
        expect(body?['count'], 5);
        expect(body?['need_content'], isFalse);
        expect(body?['ori_question'], 'flutter release');
        return {
          'results': [
            {
              'url': 'https://docs.flutter.dev',
              'title': 'Flutter',
              'summary': '最新摘要',
              'snippet': '备选摘录',
              'date': '2026-12-10',
            },
          ],
        };
      });

      final provider = DeepseekApiSearchProvider(
        client,
        originalQuestion: 'flutter release',
      );
      const profile = WebSearchProfile(
        id: 'ds1',
        name: 'DeepSeek API',
        kind: WebSearchProviderKind.deepseekApi,
        baseUrl: 'https://api.deepseek.com/v1/tools',
      );
      final scope = newScope();
      addTearDown(scope.close);
      final hit = await provider.search(
        query: 'flutter release',
        maxResults: 5,
        profile: profile,
        apiKey: 'ds-secret',
        scope: scope,
      );
      expect(hit.sources, hasLength(1));
      expect(hit.sources.single.url, 'https://docs.flutter.dev');
      expect(hit.sources.single.snippet, '最新摘要');
      expect(hit.sources.single.publishedAt, '2026-12-10');

      final missingUrlClient = _FakeWebHttpClient(
        (_, _, _, _) async => {
          'results': [
            {'title': 'No URL'},
          ],
        },
      );
      await expectLater(
        () => DeepseekApiSearchProvider(missingUrlClient).search(
          query: 'flutter',
          maxResults: 5,
          profile: profile,
          apiKey: 'ds-secret',
          scope: scope,
        ),
        throwsA(
          isA<WebFailure>().having((e) => e.code, 'code', 'invalidResponse'),
        ),
      );

      final failClient = _FakeWebHttpClient(
        (_, _, _, _) async =>
            throw const WebFailure('authentication', '搜索接口拒绝访问'),
      );
      await expectLater(
        () => DeepseekApiSearchProvider(failClient).search(
          query: 'flutter',
          maxResults: 5,
          profile: profile,
          apiKey: 'bad',
          scope: scope,
        ),
        throwsA(
          isA<WebFailure>().having((e) => e.code, 'code', 'authentication'),
        ),
      );
    });
  });

  group('CodexSearchProvider', () {
    test('发送 POST /alpha/search 并解析 output 与 results，上游 500 返回明确失败', () async {
      final client = _FakeWebHttpClient((uri, method, headers, body) async {
        expect(method, 'POST');
        expect(uri.toString(), 'https://codex.relay.example/v1/alpha/search');
        expect(headers['Authorization'], 'Bearer sk-codex');
        expect(body?['model'], 'gpt-5.4');
        expect((body?['commands'] as Map)['search_query'], [
          {'q': 'codex web search'},
        ]);
        expect((body?['settings'] as Map)['external_web_access'], isTrue);
        expect((body?['settings'] as Map)['search_context_size'], 'high');
        return {
          'output': 'Codex 搜索结论',
          'results': [
            {
              'url': 'https://openai.com/codex',
              'title': 'Codex',
              'snippet': 'Hosted search',
              'published_at': '2026-12-01',
            },
          ],
        };
      });

      final provider = CodexSearchProvider(
        client,
        accessMode: NativeSearchAccessMode.live,
        contextSize: NativeSearchContextSize.high,
      );
      const profile = WebSearchProfile(
        id: 'cx1',
        name: 'Codex Relay',
        kind: WebSearchProviderKind.codexSearch,
        baseUrl: 'https://codex.relay.example/v1',
        model: 'gpt-5.4',
      );
      final scope = newScope();
      addTearDown(scope.close);
      final hit = await provider.search(
        query: 'codex web search',
        maxResults: 5,
        profile: profile,
        apiKey: 'sk-codex',
        scope: scope,
      );
      expect(hit.answer, 'Codex 搜索结论');
      expect(hit.sources.single.url, 'https://openai.com/codex');
      expect(hit.sources.single.publishedAt, '2026-12-01');

      final errClient = _FakeWebHttpClient(
        (_, _, _, _) async => throw const WebFailure('server', '搜索服务暂时不可用'),
      );
      await expectLater(
        () => CodexSearchProvider(errClient).search(
          query: 'codex',
          maxResults: 5,
          profile: profile,
          apiKey: 'sk-codex',
          scope: scope,
        ),
        throwsA(isA<WebFailure>().having((e) => e.code, 'code', 'server')),
      );
    });
  });

  group('DeepseekSearchProvider (Messages)', () {
    test('禁用思考、发送双鉴权头并优先采用 item.snippet', () async {
      final client = _FakeWebHttpClient((uri, method, headers, body) async {
        expect(headers['x-api-key'], 'ds-key');
        expect(headers['Authorization'], 'Bearer ds-key');
        expect(body?['thinking'], {'type': 'disabled'});
        return {
          'content': [
            {
              'type': 'web_search_tool_result',
              'content': [
                {
                  'type': 'web_search_result',
                  'url': 'https://example.com/a',
                  'title': 'Title A',
                  'snippet': '优先摘录',
                },
              ],
            },
            {
              'type': 'text',
              'text': '回答',
              'citations': [
                {
                  'type': 'web_search_result_location',
                  'url': 'https://example.com/a',
                  'title': 'Title A',
                  'cited_text': '次级引用摘录',
                },
              ],
            },
          ],
        };
      });

      const profile = WebSearchProfile(
        id: 'dsm1',
        name: 'DeepSeek Messages',
        kind: WebSearchProviderKind.deepseek,
        baseUrl: 'https://api.deepseek.com/anthropic/v1',
      );
      final scope = newScope();
      addTearDown(scope.close);
      final hit = await DeepseekSearchProvider(client).search(
        query: 'test',
        maxResults: 5,
        profile: profile,
        apiKey: 'ds-key',
        scope: scope,
      );
      expect(hit.sources.single.snippet, '优先摘录');
    });
  });
}
