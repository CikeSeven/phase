import '../../../../core/utils/id.dart';
import '../../../models/native_search_config.dart';
import '../../../models/web_search_result.dart';
import '../../../models/web_search_settings.dart';
import '../web_request_scope.dart';
import 'web_http_client.dart';
import 'web_search_provider.dart';

/// Codex 独立搜索端点（`POST {baseUrl}/alpha/search`），对齐 `codex-api/src/search.rs`。
class CodexSearchProvider implements WebSearchProvider {
  const CodexSearchProvider(
    this.client, {
    this.extraHeaders = const {},
    this.accessMode = NativeSearchAccessMode.live,
    this.contextSize = NativeSearchContextSize.unspecified,
  });

  final WebHttpClient client;
  final Map<String, String> extraHeaders;
  final NativeSearchAccessMode accessMode;
  final NativeSearchContextSize contextSize;

  @override
  Future<WebSearchPage> search({
    required String query,
    required int maxResults,
    required WebSearchProfile profile,
    required String? apiKey,
    required WebRequestScope scope,
  }) async {
    final externalAccess = switch (accessMode) {
      NativeSearchAccessMode.cached => false,
      NativeSearchAccessMode.indexed => 'indexed',
      NativeSearchAccessMode.live || NativeSearchAccessMode.minimal => true,
    };
    final settings = <String, dynamic>{
      'external_web_access': externalAccess,
      if (contextSize != NativeSearchContextSize.unspecified)
        'search_context_size': contextSize.name,
    };
    final json = await client.json(
      searchEndpoint(profile, 'alpha/search'),
      scope,
      headers: {
        ...extraHeaders,
        if (apiKey != null && apiKey.isNotEmpty)
          'Authorization': 'Bearer $apiKey',
      },
      body: {
        'id': 'phase_${generateId()}',
        'model': profile.resolvedModel,
        'commands': {
          'search_query': [
            {'q': query},
          ],
        },
        'settings': settings,
        'max_output_tokens': profile.maxTokens,
      },
    );
    final answer = resultString(json['output']);
    final sources = <WebSearchSource>[];
    final seen = <String>{};
    final rawResults = json['results'];
    if (rawResults is List) {
      for (final item in rawResults) {
        if (item is! Map<String, dynamic>) continue;
        final url = resultString(item['url']);
        if (url == null || !seen.add(url)) continue;
        sources.add(
          WebSearchSource(
            url: url,
            title: resultString(item['title']),
            snippet:
                resultString(item['snippet']) ??
                resultString(item['text']) ??
                resultString(item['summary']),
            publishedAt:
                resultString(item['published_at']) ??
                resultString(item['date']),
          ),
        );
        if (sources.length >= maxResults) break;
      }
    }
    return WebSearchPage(sources: sources, answer: answer);
  }
}
