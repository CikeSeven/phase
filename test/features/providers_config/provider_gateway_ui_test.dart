import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/context_meter.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/context/context_usage_indicator.dart';
import 'package:phase/features/chat/usage/usage_panel.dart';
import 'package:phase/features/providers_config/model_budget_dialog.dart';

import 'provider_test_harness.dart';

ModelCatalog _pricedCatalog() => const ModelCatalog(
  providers: {
    'anthropic': {
      'claude-sonnet-4-5': ModelCatalogEntry(
        contextWindow: 200000,
        maxOutputTokens: 64000,
        cost: ModelCostSpec(
          input: 3.0,
          output: 15.0,
          cacheRead: 0.3,
          cacheWrite: 3.75,
        ),
      ),
    },
  },
);

ModelRequestRecord _requestRecord(
  String id, {
  required String modelId,
  TokenUsage? usage,
  String? runId,
}) => ModelRequestRecord(
  id: id,
  conversationId: 'conv-cost',
  runId: runId ?? 'run-1',
  profileId: 'p-ant',
  protocol: 'anthropicMessages',
  requestedModelId: modelId,
  createdAt: DateTime(2026),
  startedAt: DateTime(2026),
  status: ModelRequestStatus.completed,
  usageComplete: usage != null,
  usage: usage,
);

void main() {
  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色' : '浅色';

    testWidgets('$themeLabel 320dp 下选择并保存会话缓存路由', (tester) async {
      final harness = ProviderTestHarness();
      addTearDown(harness.dispose);
      await harness.seed(
        tester,
        id: 'cache',
        name: 'Responses 网关',
        baseUrl: 'https://gateway.example/v1',
        presetId: 'openai',
        protocol: ApiProtocol.openaiResponses,
        models: const [ProfileModel(id: 'gpt-6.3-astra')],
        defaultModel: 'gpt-6.3-astra',
        apiKey: 'test',
      );
      await harness.pump(
        tester,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        size: const Size(320, 760),
      );
      await tapProviderControl(tester, find.text('Responses 网关'));
      await tapProviderControl(
        tester,
        keyed('provider-cache-routing-dropdown'),
      );
      expect(keyed('provider-anthropic-cache-dropdown'), findsNothing);
      await tester.tap(find.text('会话键 · prompt_cache_key').last);
      await settleProviderAutoSave(tester);
      final profile = await tester.runAsync(
        () => harness.repository.getProfile('cache'),
      );
      expect(
        profile!.gatewayConfig.promptCacheRouting,
        PromptCacheRouting.bodyKey,
      );
    });

    testWidgets(
      '$themeLabel 320dp 窄屏大字号下选择 OpenCode Go 预设、切换协议自动同步端点并配置会话头无溢出',
      (tester) async {
        final harness = ProviderTestHarness();
        addTearDown(harness.dispose);
        await harness.pump(
          tester,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          size: const Size(320, 760),
          scale: 1.5,
        );
        await tapProviderControl(tester, keyed('add-provider'));
        await choosePreset(tester, 'opencode-go');
        expect(
          tester.widget<TextFormField>(baseUrlField).controller!.text,
          'https://opencode.ai/inference/go/openai/v1',
        );

        // 切换协议自动同步对应 OpenCode Go 官方基础地址。
        await chooseProtocol(tester, ApiProtocol.anthropicMessages);
        expect(
          tester.widget<TextFormField>(baseUrlField).controller!.text,
          'https://opencode.ai/inference/go/anthropic',
        );
        await chooseProtocol(tester, ApiProtocol.googleGenerativeAi);
        expect(
          tester.widget<TextFormField>(baseUrlField).controller!.text,
          'https://opencode.ai/inference/go/google',
        );

        // 在非 OpenAI 协议下可选择会话头 · x-opencode-session 并保存。
        await tapProviderControl(
          tester,
          keyed('provider-cache-routing-dropdown'),
        );
        expect(find.text('会话键 · prompt_cache_key'), findsNothing);
        await tester.tap(find.text('会话头 · x-opencode-session').last);
        await settleProviderUi(tester);

        // 手动改为自定义代理后切换协议不覆盖用户输入。
        await fillProviderField(
          tester,
          baseUrlField,
          'https://my-proxy.example/opencode',
        );
        await chooseProtocol(tester, ApiProtocol.openaiCompletions);
        expect(
          tester.widget<TextFormField>(baseUrlField).controller!.text,
          'https://my-proxy.example/opencode',
        );

        await tapProviderControl(tester, keyed('save-provider'));
        final saved = (await tester.runAsync(harness.repository.listProfiles))!
            .single;
        expect(saved.presetId, 'opencode-go');
        expect(saved.baseUrl, 'https://my-proxy.example/opencode');
        expect(
          saved.gatewayConfig.promptCacheRouting,
          PromptCacheRouting.opencodeSessionHeader,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('$themeLabel 320dp 宽下完成多 Key、加密请求头、SOCKS5 代理与 Anthropic 缓存配置', (
      tester,
    ) async {
      final harness = ProviderTestHarness();
      addTearDown(harness.dispose);
      await harness.seed(
        tester,
        id: 'p-ant',
        name: 'Anthropic 网关',
        baseUrl: 'https://api.anthropic.com',
        presetId: 'anthropic',
        protocol: ApiProtocol.anthropicMessages,
        models: const [ProfileModel(id: 'claude-sonnet-4-5')],
        defaultModel: 'claude-sonnet-4-5',
        apiKey: 'sk-ant-legacy-1234',
      );
      await harness.pump(
        tester,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        size: const Size(320, 760),
      );
      await tapProviderControl(tester, find.text('Anthropic 网关'));

      // 1. 多 API Key：导入旧单 Key + 添加第 2 把 + 切换顺序轮询。
      await tapProviderControl(tester, keyed('provider-api-keys-row'));

      await tester.tap(keyed('import-legacy-api-key'));
      await tester.pumpAndSettle();
      expect(find.text('主密钥'), findsOneWidget);

      await tester.tap(keyed('add-pool-api-key'));
      await tester.pumpAndSettle();
      await tester.enterText(keyed('pool-key-label-input'), '备用密钥');
      await tester.enterText(
        keyed('pool-key-secret-input'),
        'sk-ant-backup-5678',
      );
      await tester.tap(keyed('confirm-pool-key'));
      await tester.pumpAndSettle();
      expect(find.text('备用密钥'), findsOneWidget);

      await tester.tap(find.text('顺序轮询'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('save-pool-api-keys'));
      await settleProviderAutoSave(tester);
      expect(find.text('已启用 2 / 2 把 · 顺序轮询'), findsOneWidget);

      // 2. 自定义加密请求头：校验非法名/重名、保存后不回显明文。
      await tapProviderControl(tester, keyed('provider-headers-row'));

      await tester.tap(keyed('add-custom-header'));
      await tester.pumpAndSettle();
      await tester.enterText(keyed('custom-header-name-input'), 'Bad Header!');
      await tester.enterText(
        keyed('custom-header-value-input'),
        'secret-token-xyz',
      );
      await tester.tap(keyed('confirm-custom-header'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ASCII'), findsOneWidget);

      await tester.enterText(
        keyed('custom-header-name-input'),
        'X-Gateway-Token',
      );
      await tester.tap(keyed('confirm-custom-header'));
      await tester.pumpAndSettle();

      // 重复请求头名（忽略大小写）应被拒绝。
      await tester.tap(keyed('add-custom-header'));
      await tester.pumpAndSettle();
      await tester.enterText(
        keyed('custom-header-name-input'),
        'x-gateway-token',
      );
      await tester.enterText(
        keyed('custom-header-value-input'),
        'another-value',
      );
      await tester.tap(keyed('confirm-custom-header'));
      await tester.pumpAndSettle();
      expect(find.text('已存在同名请求头'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 明文内容绝不展示在列表中。
      expect(find.textContaining('secret-token-xyz'), findsNothing);
      await tester.tap(keyed('save-custom-headers'));
      await settleProviderAutoSave(tester);
      expect(find.text('已配置 1 项（加密存储）'), findsOneWidget);

      // 3. 代理设置：快捷解析 SOCKS5 含账号密码 URL，保存后再清除认证并校验旧槽位释放。
      await tapProviderControl(tester, keyed('provider-proxy-row'));
      await tester.tap(keyed('proxy-mode-dropdown'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SOCKS5 代理').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        keyed('proxy-quick-url'),
        'socks5://u1:p1@127.0.0.1:1080',
      );
      await tester.tap(keyed('proxy-parse-url'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('confirm-proxy-config'));
      await settleProviderAutoSave(tester);
      expect(find.text('SOCKS5 · 127.0.0.1:1080 · 已设认证'), findsOneWidget);

      // 4. Anthropic Prompt 缓存档位切换为 1 小时。
      await tapProviderControl(
        tester,
        keyed('provider-anthropic-cache-dropdown'),
      );
      await tester.tap(find.text('1 小时（扩展缓存）').last);
      await settleProviderAutoSave(tester);

      // 校验自动保存落库及加密存储内容。
      final saved = await tester.runAsync(
        () => harness.repository.getProfile('p-ant'),
      );
      expect(saved, isNotNull);
      expect(saved!.gatewayConfig.apiKeys, hasLength(2));
      expect(
        saved.gatewayConfig.apiKeyRotationMode,
        ApiKeyRotationMode.roundRobin,
      );
      expect(saved.gatewayConfig.customHeaders, hasLength(1));
      expect(
        saved.gatewayConfig.anthropicCacheRetention,
        AnthropicCacheRetention.long,
      );
      final oldProxyRef = saved.gatewayConfig.proxy.credentialsRef;
      expect(oldProxyRef, isNotNull);
      final storedCreds = await tester.runAsync(
        () => harness.repository.credentialResolver.resolve(
          saved,
          advanceRotation: false,
        ),
      );
      expect(storedCreds!.customHeaders['X-Gateway-Token'], 'secret-token-xyz');
      expect(storedCreds.proxy.credentials?.username, 'u1');
      expect(storedCreds.proxy.credentials?.password, 'p1');

      // 再次打开代理弹窗并清除已保存认证，确认旧凭据槽位被删除。
      await tapProviderControl(tester, keyed('provider-proxy-row'));
      await tester.tap(keyed('proxy-toggle-clear-auth'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('confirm-proxy-config'));
      await settleProviderAutoSave(tester);

      final cleared = await tester.runAsync(
        () => harness.repository.getProfile('p-ant'),
      );
      expect(cleared!.gatewayConfig.proxy.credentialsRef, isNull);
      expect(
        harness.keyStorage.keys.containsKey('provider_proxy_$oldProxyRef'),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('$themeLabel 320dp 窄屏大字号下配置自定义服务商超时并恢复默认无溢出', (tester) async {
      final harness = ProviderTestHarness();
      addTearDown(harness.dispose);
      await harness.seed(
        tester,
        id: 'p-timeout',
        name: '超时测试网关',
        baseUrl: 'https://api.example.com/v1',
        presetId: 'openai',
        protocol: ApiProtocol.openaiCompletions,
        models: const [ProfileModel(id: 'gpt-4o')],
        defaultModel: 'gpt-4o',
        apiKey: 'sk-timeout',
      );
      await harness.pump(
        tester,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        size: const Size(320, 760),
        scale: 1.5,
      );
      await tapProviderControl(tester, find.text('超时测试网关'));

      expect(find.text('默认 · 首字 600 秒'), findsOneWidget);
      await tapProviderControl(tester, keyed('provider-timeout-row'));

      // 非法数值被拦截，不关闭弹窗。
      await tester.enterText(keyed('timeout-first-byte-input'), '0');
      await tester.tap(keyed('confirm-timeout-config'));
      await tester.pumpAndSettle();
      expect(find.text('首字超时须在 1–3600 秒之间'), findsOneWidget);

      await tester.enterText(keyed('timeout-first-byte-input'), '3600');
      await tester.enterText(keyed('timeout-chunk-idle-input'), '3600');
      await tester.enterText(keyed('timeout-connect-input'), '500');
      await tester.tap(keyed('confirm-timeout-config'));
      await tester.pumpAndSettle();
      expect(find.text('连接超时须在 1–300 秒之间'), findsOneWidget);

      // 4 位极值与合法上限组合正常应用并落库，且大字号窄屏无溢出。
      await tester.enterText(keyed('timeout-connect-input'), '300');
      await tester.tap(keyed('confirm-timeout-config'));
      await settleProviderAutoSave(tester);
      expect(find.text('首字 3600 秒 · 空闲 3600 秒 · 连接 300 秒'), findsOneWidget);

      final saved = await tester.runAsync(
        () => harness.repository.getProfile('p-timeout'),
      );
      expect(
        saved!.gatewayConfig.timeouts,
        const ProviderTimeoutConfig(
          connectTimeoutSeconds: 300,
          firstByteTimeoutSeconds: 3600,
          chunkIdleTimeoutSeconds: 3600,
        ),
      );

      // 再次打开弹窗验证回显并一键恢复默认。
      await tapProviderControl(tester, keyed('provider-timeout-row'));
      expect(find.text('3600'), findsNWidgets(2));
      expect(find.text('300'), findsOneWidget);
      await tester.tap(keyed('reset-timeout-config'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('confirm-timeout-config'));
      await settleProviderAutoSave(tester);
      expect(find.text('默认 · 首字 600 秒'), findsOneWidget);

      final reset = await tester.runAsync(
        () => harness.repository.getProfile('p-timeout'),
      );
      expect(reset!.gatewayConfig.timeouts.isDefault, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('ModelBudgetDialog 校验非法 JSON 与受保护核心字段，并正确保存温度/Top P/扩展参数', (
    tester,
  ) async {
    ModelBudgetOverride? savedDraft;
    final container = ProviderContainer(
      overrides: [
        modelCatalogProvider.overrideWith((ref) async => _pricedCatalog()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: ModelBudgetDialog(
              presetId: 'anthropic',
              model: const ProfileModel(id: 'claude-sonnet-4-5'),
              onSave: (draft) async {
                savedDraft = draft;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 非法 JSON 被拦下。
    await tester.enterText(keyed('model-extra-body-input'), '{bad json');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('合法 JSON 对象'), findsOneWidget);
    expect(savedDraft, isNull);

    // 尝试覆盖受保护字段 stream 被拦下。
    await tester.enterText(
      keyed('model-extra-body-input'),
      '{"stream": false}',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('核心协议字段'), findsOneWidget);
    expect(savedDraft, isNull);

    // 输入合法参数并保存。
    await tester.enterText(keyed('model-temperature-input'), '0.4');
    await tester.enterText(keyed('model-top-p-input'), '0.95');
    await tester.enterText(
      keyed('model-extra-body-input'),
      '{"seed": 42, "stop": ["END"]}',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(savedDraft, isNotNull);
    expect(savedDraft!.temperature, 0.4);
    expect(savedDraft!.topP, 0.95);
    expect(savedDraft!.extraBody, {
      'seed': 42,
      'stop': ['END'],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('UsagePanel 与 ContextUsageIndicator 正确展示目录费用、未知单价与明细入口', (
    tester,
  ) async {
    final catalog = _pricedCatalog();
    final requests = [
      // 1M uncached @ $3 + 500k output @ $15 = $3 + $7.5 = $10.50
      _requestRecord(
        'r1',
        modelId: 'claude-sonnet-4-5',
        usage: const TokenUsage(
          promptTokens: 1000000,
          outputTokens: 500000,
          totalTokens: 1500000,
        ),
      ),
      // 目录无价格的模型 -> 必须标记未知，绝不伪造 $0。
      _requestRecord(
        'r2',
        modelId: 'private-self-hosted-model',
        usage: const TokenUsage(
          promptTokens: 2000,
          outputTokens: 1000,
          totalTokens: 3000,
        ),
      ),
    ];

    final preview = ContextBuild(
      const [],
      16000,
      const ContextBudget(contextWindow: 200000),
      measurement: ContextMeasurement(
        conversationId: 'conv-cost',
        branchHeadId: 'u1',
        generation: 'original',
        configurationFingerprint: 'cfg',
        configurationSnapshot: const {},
        inputFingerprint: 'in',
        messageIds: const ['u1'],
        localInputTokens: 16000,
        estimatedInputTokens: 16000,
        windowTokens: 200000,
        outputReserveTokens: 4096,
        marginTokens: 1024,
        windowSource: ContextWindowSource.catalog,
        outputReserveSource: OutputReserveSource.localDefault,
        systemTokens: 0,
        toolTokens: 0,
        messageTokens: 16000,
        imageTokens: 0,
        measuredAt: DateTime(2026),
        triggerTokens: 140000,
        targetTokens: 90000,
      ),
    );

    final container = ProviderContainer(
      overrides: [
        modelCatalogProvider.overrideWith((ref) async => catalog),
        contextPreviewProvider('conv-cost')
            .overrideWith((ref) => Future.value(preview)),
        conversationRequestsProvider('conv-cost')
            .overrideWith((ref) => Stream.value(requests)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: Center(
              child: ContextUsageIndicator(conversationId: 'conv-cost'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 点击圆环展开浮层，看到紧凑费用摘要与「明细」入口。
    await tester.tap(keyed('chat-context-usage'));
    await tester.pumpAndSettle();
    expect(find.text('会话预估费用'), findsOneWidget);
    expect(find.text('\$10.50（部分）'), findsOneWidget);

    // 点击「明细」直达用量与费用面板，看到部分覆盖摘要与未知单价提示。
    await tester.tap(keyed('open-usage-details-sheet'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsOneWidget);
    expect(find.byType(UsagePanel), findsOneWidget);
    expect(find.textContaining('已估算费用：\$10.50'), findsOneWidget);
    expect(find.textContaining('覆盖 1/2 次'), findsOneWidget);
    expect(find.textContaining('1 次未知单价'), findsOneWidget);

    // 展开第 2 次未知单价请求，确认明确显示「未知（目录无该模型单价）」。
    final unknownTile = find.textContaining('private-self-hosted-model');
    await tester.ensureVisible(unknownTile);
    await tester.pumpAndSettle();
    expect(find.text('private-self-hosted-model · 费用未知'), findsOneWidget);
    await tester.tap(unknownTile);
    await tester.pumpAndSettle();
    expect(find.textContaining('未知（目录无该模型单价）'), findsOneWidget);
    expect(
      formatUsdCost(
        estimateRequestCost(
          requests.first,
          catalog: catalog,
          presetId: 'anthropic',
        ).totalUsd!,
      ),
      '\$10.50',
    );
    expect(tester.takeException(), isNull);
  });
}
