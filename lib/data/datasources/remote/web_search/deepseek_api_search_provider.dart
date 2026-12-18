import 'dart:async';

import '../../../../core/error/failure.dart';
import '../../../models/web_search_result.dart';
import '../../../models/web_search_settings.dart';
import '../web_request_scope.dart';
import 'web_http_client.dart';
import 'web_search_provider.dart';

/// 从 DeepSeek 任意模型端点推导其 Search API 基址（`{origin}/v1/tools`）。
///
/// 对齐 `deepseek-harness`：例如 `https://api.deepseek.com` 或
/// `https://api.deepseek.com/anthropic` 均映射为 `https://api.deepseek.com/v1/tools`。
String deriveDeepseekSearchApiBaseUrl(String providerBaseUrl) {
  final uri = Uri.tryParse(providerBaseUrl.trim());
  if (uri == null || uri.host.isEmpty) {
    return WebSearchProviderKind.deepseekApi.defaultBaseUrl;
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: '/v1/tools',
  ).toString();
}

/// DeepSeek Search API 直连（`POST {baseUrl}/search`）：不发起辅助模型请求，零额外模型 token。
class DeepseekApiSearchProvider implements WebSearchProvider {
  DeepseekApiSearchProvider(
    this.client, {
    this.extraHeaders = const {},
    this.requestsPerSecond = defaultRequestsPerSecond,
    this.originalQuestion,
  });

  static const defaultRequestsPerSecond = 5;
  static const _maxOriginalQuestionChars = 128;

  final WebHttpClient client;
  final Map<String, String> extraHeaders;
  final int requestsPerSecond;
  final String? originalQuestion;
  final _starts = <int>[];

  @override
  Future<WebSearchPage> search({
    required String query,
    required int maxResults,
    required WebSearchProfile profile,
    required String? apiKey,
    required WebRequestScope scope,
  }) async {
    await _waitForRequestSlot(scope);
    final bounded = _boundedQuestion(originalQuestion);
    final json = await client.json(
      searchEndpoint(profile, 'search'),
      scope,
      headers: {
        ...extraHeaders,
        if (apiKey != null && apiKey.isNotEmpty)
          'Authorization': 'Bearer $apiKey',
      },
      body: {
        'query': query,
        'count': maxResults.clamp(1, 50),
        'need_content': false,
        if (bounded != null) 'ori_question': bounded,
      },
    );
    final results = resultObjects(json['results']);
    final sources = <WebSearchSource>[];
    for (final item in results) {
      final url = resultString(item['url']);
      if (url == null) {
        throw const WebFailure(
          'invalidResponse',
          'DeepSeek Search API 缺少来源 URL',
        );
      }
      final title = resultString(item['title']);
      final summary = resultString(item['summary']);
      final snippet = resultString(item['snippet']);
      final date = resultString(item['date']);
      sources.add(
        WebSearchSource(
          url: url,
          title: title,
          snippet: summary ?? snippet,
          publishedAt: date,
        ),
      );
    }
    return WebSearchPage(sources: sources);
  }

  /// 对齐 DeepSeek Search API 账号级 5 QPS 限流，等待期间受取消与超时作用域约束。
  Future<void> _waitForRequestSlot(WebRequestScope scope) async {
    final limit = requestsPerSecond < 1 ? 1 : requestsPerSecond;
    while (true) {
      scope.check();
      final now = DateTime.now().millisecondsSinceEpoch;
      while (_starts.isNotEmpty && _starts.first <= now - 1000) {
        _starts.removeAt(0);
      }
      if (_starts.length < limit) {
        _starts.add(now);
        return;
      }
      final waitMs = (_starts.first + 1001 - now).clamp(1, 1001);
      await scope.guard(Future<void>.delayed(Duration(milliseconds: waitMs)));
    }
  }

  static String? _boundedQuestion(String? raw) {
    if (raw == null) return null;
    final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return null;
    final runes = collapsed.runes.toList(growable: false);
    if (runes.length <= _maxOriginalQuestionChars) return collapsed;
    return String.fromCharCodes(runes.take(_maxOriginalQuestionChars));
  }
}
