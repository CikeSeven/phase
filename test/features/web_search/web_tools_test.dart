import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/web_search_result.dart';
import 'package:phase/data/models/web_search_settings.dart';
import 'package:phase/data/repositories/web_search_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/web_search/web_tools.dart';

class _StubWebSearchRepository implements WebSearchRepository {
  _StubWebSearchRepository({this.onSearch, this.onFetch});

  final Future<WebSearchResult> Function(List<String> queries, int? maxResults)?
  onSearch;
  final Future<WebFetchResult> Function(String url)? onFetch;

  @override
  Future<WebSearchResult> search(
    WebSearchSettings settings,
    List<String> queries, {
    int? maxResults,
    Future<void>? cancellation,
  }) => onSearch!(queries, maxResults);

  @override
  Future<WebFetchResult> fetch(
    WebSearchSettings settings,
    String url, {
    Future<void>? cancellation,
  }) => onFetch!(url);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopToolStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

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
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

void main() {
  final ctx = ToolContext(
    conversationId: 'c1',
    runId: 'r1',
    toolCallId: 'tc-web',
    storage: _NoopToolStorage(),
    attachments: const [],
  );

  test('buildWebTools 严格尊重搜索与网页读取开关', () {
    final repo = _StubWebSearchRepository();
    expect(
      buildWebTools(
        repo,
        const WebSearchSettings(searchEnabled: false, fetchEnabled: false),
      ),
      isEmpty,
    );
    expect(
      buildWebTools(
        repo,
        const WebSearchSettings(searchEnabled: true, fetchEnabled: false),
      ).map((t) => t.name),
      ['web_search'],
    );
    expect(
      buildWebTools(
        repo,
        const WebSearchSettings(searchEnabled: true, fetchEnabled: true),
      ).map((t) => t.name),
      ['web_search', 'web_fetch'],
    );
  });

  test('WebSearchTool 校验参数、成功返回结构化来源并正确映射失败/取消', () async {
    const settings = WebSearchSettings(
      searchEnabled: true,
      fetchEnabled: true,
      maxQueries: 3,
      maxResults: 5,
    );
    var mode = 'ok';
    int? seenMax;
    final repo = _StubWebSearchRepository(
      onSearch: (queries, maxResults) async {
        seenMax = maxResults;
        if (mode == 'cancelled') {
          throw const WebFailure('cancelled', '搜索已取消');
        }
        if (mode == 'fail') {
          throw const WebFailure('providerError', '搜索服务暂时不可用');
        }
        return WebSearchResult(
          queries: queries,
          sources: const [
            WebSearchSource(
              url: 'https://docs.flutter.dev',
              title: 'Flutter Docs',
              snippet: 'Build apps for any screen',
            ),
          ],
          answers: const [],
          retrievedAt: DateTime.utc(2026, 12, 9),
          truncated: false,
        );
      },
    );

    final tool = WebSearchTool(repo, settings);
    expect(tool.validateArguments(const {'queries': 'not-a-list'}), isNotNull);
    expect(
      tool.validateArguments(const {
        'queries': ['a'],
        'max_results': 99,
      }),
      isNotNull,
    );

    final ok = await tool.execute(
      const {
        'queries': ['flutter'],
        'max_results': 8,
      },
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect(seenMax, 8);
    final parsed = WebSearchResult.tryParse(ok.content);
    expect(parsed?.sources.single.title, 'Flutter Docs');

    mode = 'cancelled';
    final cancelled = await tool.execute(
      const {
        'queries': ['flutter'],
      },
      ctx,
      RunCancellation(),
    );
    expect(cancelled.cancelled, isTrue);

    mode = 'fail';
    final failed = await tool.execute(
      const {
        'queries': ['flutter'],
      },
      ctx,
      RunCancellation(),
    );
    expect(failed.ok, isFalse);
    expect(failed.errorCode, 'providerError');
  });

  test('WebFetchTool 拒绝非法协议、区分 HTTP 2xx 与非 2xx 错误状态', () async {
    const settings = WebSearchSettings(searchEnabled: true, fetchEnabled: true);
    var status = 200;
    final repo = _StubWebSearchRepository(
      onFetch: (url) async => WebFetchResult(
        url: url,
        statusCode: status,
        content: status == 200 ? '正文内容' : 'Not Found',
        title: '示例页',
        retrievedAt: DateTime.utc(2026, 12, 9),
        truncated: false,
      ),
    );
    final tool = WebFetchTool(repo, settings);

    expect(
      tool.validateArguments(const {'url': 'file:///etc/passwd'}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'url': 'https://example.com'}),
      isNull,
    );

    final ok = await tool.execute(
      const {'url': 'https://example.com/article'},
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect((jsonDecode(ok.content) as Map)['content'], '正文内容');

    status = 404;
    final notFound = await tool.execute(
      const {'url': 'https://example.com/404'},
      ctx,
      RunCancellation(),
    );
    expect(notFound.ok, isFalse);
    expect(notFound.errorCode, 'http404');
  });
}
