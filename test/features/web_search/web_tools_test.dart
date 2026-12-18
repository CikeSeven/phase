import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/key_store.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/web_search_result.dart';
import 'package:phase/data/models/web_search_settings.dart';
import 'package:phase/data/repositories/provider_credential_resolver.dart';
import 'package:phase/data/repositories/web_search_repository.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_call_display.dart';
import 'package:phase/features/web_search/native_web_search_card.dart';
import 'package:phase/features/web_search/web_tools.dart';

class _MemoryKeyStore implements KeyStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _StubWebSearchRepository implements WebSearchRepository {
  _StubWebSearchRepository({this.onSearch, this.onDirectSearch, this.onFetch});

  final Future<WebSearchResult> Function(List<String> queries, int? maxResults)?
  onSearch;
  final Future<WebSearchResult> Function(
    String providerBaseUrl,
    NativeSearchStrategy strategy,
    List<String> queries,
  )?
  onDirectSearch;
  final Future<WebFetchResult> Function(String url)? onFetch;

  @override
  Future<WebSearchResult> search(
    WebSearchSettings settings,
    List<String> queries, {
    int? maxResults,
    Future<void>? cancellation,
  }) => onSearch!(queries, maxResults);

  @override
  Future<WebSearchResult> searchWithDirectProvider({
    required WebSearchSettings snapshot,
    required ResolvedNativeSearch nativeSearch,
    required String providerBaseUrl,
    required String modelId,
    required ProviderRuntimeCredentials credentials,
    required List<String> queries,
    int? maxResults,
    Future<void>? cancellation,
  }) => onDirectSearch!(providerBaseUrl, nativeSearch.strategy, queries);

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

  test('buildWebTools 按原生搜索策略替换内置 web_search（保留 web_fetch）', () async {
    final store = _MemoryKeyStore();
    final keyStorage = SecureKeyStorage(store);
    await keyStorage.write('p-ds', 'ds-key');
    final resolver = ProviderCredentialResolver(keyStorage);
    final dsProfile = ProviderProfile(
      id: 'p-ds',
      name: 'DeepSeek',
      presetId: 'deepseek',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.deepseek.com/v1',
      requiresKey: true,
      createdAt: DateTime(2026),
    );
    NativeSearchStrategy? seenStrategy;
    final repo = _StubWebSearchRepository(
      onDirectSearch: (profile, strategy, queries) async {
        seenStrategy = strategy;
        return WebSearchResult(
          queries: queries,
          sources: const [
            WebSearchSource(url: 'https://deepseek.com', title: 'DeepSeek'),
          ],
          answers: const [],
          retrievedAt: DateTime.utc(2026, 12, 18),
          truncated: false,
        );
      },
    );

    // 1. 回合内原生搜索（Codex Responses）：移除 web_search，保留 web_fetch。
    final inTurnTools = buildWebTools(
      repo,
      const WebSearchSettings(searchEnabled: true, fetchEnabled: true),
      nativeSearch: const ResolvedNativeSearch(
        strategy: NativeSearchStrategy.openaiResponses,
      ),
    );
    expect(inTurnTools.map((t) => t.name), ['web_fetch']);

    // 2. 供应商直连搜索（DeepSeek Search API）：即使全局 searchEnabled=false 也替换提供 web_search。
    final directTools = buildWebTools(
      repo,
      const WebSearchSettings(searchEnabled: false, fetchEnabled: true),
      nativeSearch: const ResolvedNativeSearch(
        strategy: NativeSearchStrategy.deepseekSearchApi,
      ),
      providerProfile: dsProfile,
      modelId: 'deepseek-chat',
      credentials: resolver,
    );
    expect(directTools.map((t) => t.name), ['web_search', 'web_fetch']);
    expect(directTools.first, isA<ProviderDirectWebSearchTool>());
    final directOutcome = await directTools.first.execute(
      const {
        'queries': ['deepseek search'],
      },
      ctx,
      RunCancellation(),
    );
    expect(directOutcome.ok, isTrue);
    expect(seenStrategy, NativeSearchStrategy.deepseekSearchApi);

    // 3. Moonshot $web_search：替换为透传工具并原样回传参数 JSON，展示层不落入原始 JSON。
    final moonshotTools = buildWebTools(
      repo,
      const WebSearchSettings(searchEnabled: true, fetchEnabled: false),
      nativeSearch: const ResolvedNativeSearch(
        strategy: NativeSearchStrategy.moonshotBuiltinSearch,
      ),
    );
    expect(moonshotTools.map((t) => t.name), [r'$web_search']);
    final passthrough = await moonshotTools.single.execute(
      const {'query': 'kimi'},
      ctx,
      RunCancellation(),
    );
    expect(passthrough.ok, isTrue);
    expect(jsonDecode(passthrough.content), {'query': 'kimi'});
    final record = ToolCallRecord(
      id: 'tc-ms',
      runId: 'r1',
      assistantMessageId: 'm1',
      providerCallId: 'call_1',
      toolName: r'$web_search',
      arguments: const {'query': 'kimi'},
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.succeeded,
      result: passthrough.content,
      createdAt: DateTime(2026),
    );
    expect(ToolCallDisplay.detail(record), 'kimi');
    expect(ToolCallDisplay.fromRecord(record).output, '已交由服务端执行联网搜索并返回结果');
  });

  testWidgets('NativeWebSearchCard 在浅色与深色主题下覆盖搜索中、展开来源、失败与 open_page 态', (
    tester,
  ) async {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(theme.brightness),
          theme: theme,
          home: Scaffold(
            body: ListView(
              children: [
                NativeWebSearchCard(
                  snapshot: const NativeWebSearchSnapshot(
                    status: 'searching',
                    queries: ['codex web search'],
                  ),
                  retrievedAt: DateTime(2026, 12, 18),
                ),
                NativeWebSearchCard(
                  snapshot: const NativeWebSearchSnapshot(
                    status: 'completed',
                    queries: ['flutter 3.32'],
                    sources: [
                      WebSearchSource(
                        url: 'https://docs.flutter.dev',
                        title: 'Flutter Docs',
                        snippet: 'Release notes',
                      ),
                    ],
                  ),
                  retrievedAt: DateTime(2026, 12, 18),
                ),
                NativeWebSearchCard(
                  snapshot: const NativeWebSearchSnapshot(
                    status: 'failed',
                    error: 'rate_limit_exceeded',
                  ),
                  retrievedAt: DateTime(2026, 12, 18),
                  initiallyExpanded: true,
                ),
                NativeWebSearchCard(
                  snapshot: const NativeWebSearchSnapshot(
                    status: 'completed',
                    action: 'open_page',
                    url: 'https://openai.com/codex',
                  ),
                  retrievedAt: DateTime(2026, 12, 18),
                  initiallyExpanded: true,
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('搜索中…'), findsOneWidget);
      expect(find.text('1 个来源'), findsOneWidget);
      expect(find.text('rate_limit_exceeded'), findsOneWidget);
      expect(find.text('https://openai.com/codex'), findsNWidgets(2));

      await tester.tap(find.text('1 个来源'));
      // 第一张卡片处于 searching 循环动效态，直接推进展开时长而不使用 pumpAndSettle。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 380));
      expect(find.text('Flutter Docs'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    // 无结构化来源的已完成原生搜索不误报「没有找到匹配来源」，且收起动效起手即动、反向连续。
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: NativeWebSearchCard(
            key: const ValueKey('ns-motion-card'),
            snapshot: const NativeWebSearchSnapshot(
              status: 'completed',
              queries: ['grok release timeline'],
            ),
            retrievedAt: DateTime(2026, 12, 18),
            initiallyExpanded: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('服务端已完成检索'), findsOneWidget);
    expect(find.text('没有找到匹配来源'), findsNothing);

    final cardFinder = find.byKey(const ValueKey('ns-motion-card'));
    final expandedHeight = tester.getSize(cardFinder).height;
    // 点击收起：20% 时长内（约 72ms）高度已收拢超过 40%，中途再次点击无缝衔接。
    await tester.tap(find.text('已完成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 72));
    final earlyCollapseHeight = tester.getSize(cardFinder).height;
    await tester.pump(const Duration(milliseconds: 350));
    final collapsedHeight = tester.getSize(cardFinder).height;
    final totalDelta = expandedHeight - collapsedHeight;
    expect(totalDelta, greaterThan(20));
    expect(
      (expandedHeight - earlyCollapseHeight) / totalDelta,
      greaterThan(0.4),
    );

    // 再次展开并在中途反向收起，确认下一帧高度连续无跳变。
    await tester.tap(find.text('已完成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final midHeight = tester.getSize(cardFinder).height;
    await tester.tap(find.text('已完成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final nextFrameHeight = tester.getSize(cardFinder).height;
    expect(nextFrameHeight, lessThanOrEqualTo(midHeight + 0.5));
    expect((midHeight - nextFrameHeight).abs(), lessThan(totalDelta * 0.35));

    // 编排层将原生搜索计入步骤与针脚总结。
    final message = ChatMessage(
      id: 'm-ns',
      conversationId: 'c1',
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      createdAt: DateTime(2026, 12, 18),
      parts: const [
        ProviderPart(
          partId: 'provider_0',
          protocol: 'openai_responses',
          modelId: 'gpt-5.4',
          data: {
            'kind': 'native_web_search',
            'status': 'completed',
            'action': 'search',
            'queries': ['codex'],
            'sources': [
              {'url': 'https://openai.com', 'title': 'OpenAI'},
            ],
          },
        ),
        TextPart(text: '搜索结果总结'),
      ],
    );
    final compiled = compileTurnChoreography(
      message: message,
      isRunning: false,
      isError: false,
      showEndActions: false,
    );
    expect(compiled.steps, hasLength(1));
    expect(compiled.steps.single, isA<NativeWebSearchChoreographyRow>());
    expect(compiled.summaryText, contains('搜索'));
  });
}
