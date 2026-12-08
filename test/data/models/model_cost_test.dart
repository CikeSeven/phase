import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/token_usage.dart';

void main() {
  final catalog = ModelCatalog.slimFromModelsDevJson({
    'anthropic': {
      'models': {
        'claude-sonnet-4-6': {
          'limit': {'context': 1000000, 'output': 64000},
          'cost': {
            'input': 3,
            'output': 15,
            'cache_read': 0.3,
            'cache_write': 3.75,
          },
        },
        'claude-no-cache-price': {
          'limit': {'context': 200000, 'output': 8192},
          'cost': {'input': 3, 'output': 15},
        },
      },
    },
    'openai': {
      'models': {
        'gpt-5': {
          'limit': {'context': 400000, 'output': 128000},
          'cost': {
            'input': 1.25,
            'output': 10,
            'cache_read': 0.125,
            'tiers': [
              {
                'input': 2.5,
                'output': 15,
                'cache_read': 0.25,
                'tier': {'type': 'context', 'size': 272000},
              },
            ],
          },
        },
        'gpt-legacy-tier': {
          'limit': {'context': 400000, 'output': 64000},
          'cost': {
            'input': 2,
            'output': 8,
            'context_over_200k': {'input': 4, 'output': 16},
          },
        },
      },
    },
    'google': {
      'models': {
        'gemma-free': {
          'limit': {'context': 128000, 'output': 8192},
          'cost': {'input': 0, 'output': 0},
        },
      },
    },
    'third-party-no-cost': {
      'models': {
        // 仅有 limit 无 cost，测试 lookupCostMatch 不会误命中缺价条目。
        'claude-sonnet-4-6': {
          'limit': {'context': 200000, 'output': 8192},
        },
      },
    },
  });

  ModelRequestRecord record({
    String id = 'req-1',
    String profileId = 'p1',
    String requestedModelId = 'claude-sonnet-4-6',
    String? responseModelId,
    TokenUsage? usage,
    ModelRequestStatus status = ModelRequestStatus.completed,
    bool isInherited = false,
    DateTime? startedAt,
  }) => ModelRequestRecord(
    id: id,
    conversationId: 'c1',
    runId: 'r1',
    profileId: profileId,
    protocol: 'anthropicMessages',
    requestedModelId: requestedModelId,
    responseModelId: responseModelId,
    status: status,
    usage: usage,
    isInherited: isInherited,
    startedAt: startedAt ?? DateTime.utc(2026, 12, 8),
    createdAt: DateTime.utc(2026, 12, 8),
  );

  group('ModelCostSpec 与目录往返', () {
    test('models.dev 解析支持 tiers 与旧版 context_over_200k 并完整往返', () {
      final restored = ModelCatalog.tryParse(jsonEncode(catalog.toJson()));
      expect(restored, isNotNull);

      final gpt5 = restored!.lookup('openai', 'gpt-5')?.cost;
      expect(gpt5, isNotNull);
      expect(gpt5!.input, 1.25);
      expect(gpt5.output, 10.0);
      expect(gpt5.cacheRead, 0.125);
      expect(gpt5.tiers, hasLength(1));
      expect(gpt5.tiers.single.inputTokensAbove, 272000);
      expect(gpt5.tiers.single.input, 2.5);

      final legacy = restored.lookup('openai', 'gpt-legacy-tier')?.cost;
      expect(legacy?.tiers.single.inputTokensAbove, 200000);
      expect(legacy?.tiers.single.output, 16.0);
    });

    test('v2 缓存自动失效以便升级到带单价的 v3 目录', () {
      expect(
        ModelCatalog.tryParse(
          '{"v":2,"providers":{"anthropic":{"claude-sonnet-4-6":{"c":200000}}}}',
        ),
        isNull,
      );
    });
  });

  group('estimateRequestCost', () {
    test('Anthropic 5m 与 1h 缓存写入按各自费率精确计费', () {
      final est = estimateRequestCost(
        record(
          usage: const TokenUsage(
            promptTokens: 200000,
            uncachedInputTokens: 50000,
            cacheReadTokens: 100000,
            cacheWriteTokens: 50000,
            cacheWrite1hTokens: 20000,
            outputTokens: 10000,
          ),
        ),
        catalog: catalog,
        presetId: 'anthropic',
      );
      expect(est.status, CostEstimateStatus.estimated);
      // uncached: 50k * 3 / 1M = 0.15
      // cacheRead: 100k * 0.3 / 1M = 0.03
      // cacheWrite: 30k * 3.75 / 1M (0.1125) + 20k * (3*2) / 1M (0.12) = 0.2325
      // output: 10k * 15 / 1M = 0.15
      // total = 0.5625
      expect(est.inputUsd, closeTo(0.15, 1e-9));
      expect(est.cacheReadUsd, closeTo(0.03, 1e-9));
      expect(est.cacheWriteUsd, closeTo(0.2325, 1e-9));
      expect(est.outputUsd, closeTo(0.15, 1e-9));
      expect(est.totalUsd, closeTo(0.5625, 1e-9));
    });

    test('Anthropic 省略缓存桶时仍可按未缓存输入与输出估算', () {
      final est = estimateRequestCost(
        record(
          usage: const TokenUsage(
            uncachedInputTokens: 100000,
            outputTokens: 20000,
          ),
        ),
        catalog: catalog,
      );
      expect(est.status, CostEstimateStatus.estimated);
      expect(est.totalUsd, closeTo(0.3 + 0.3, 1e-9));
    });

    test('长上下文阶梯价在刚好等于阈值时不升档，超过阈值时切换高档价', () {
      final atThreshold = estimateRequestCost(
        record(
          requestedModelId: 'gpt-5',
          usage: const TokenUsage(
            promptTokens: 272000,
            uncachedInputTokens: 272000,
            outputTokens: 10000,
          ),
        ),
        catalog: catalog,
        presetId: 'openai',
      );
      expect(atThreshold.appliedTierAbove, isNull);
      expect(atThreshold.totalUsd, closeTo(272000 * 1.25 / 1e6 + 0.1, 1e-9));

      final overThreshold = estimateRequestCost(
        record(
          requestedModelId: 'gpt-5',
          usage: const TokenUsage(
            promptTokens: 300000,
            uncachedInputTokens: 200000,
            cacheReadTokens: 100000,
            outputTokens: 10000,
          ),
        ),
        catalog: catalog,
        presetId: 'openai',
      );
      expect(overThreshold.appliedTierAbove, 272000);
      // 200k * 2.5 + 100k * 0.25 + 10k * 15 = 0.5 + 0.025 + 0.15 = 0.675
      expect(overThreshold.totalUsd, closeTo(0.675, 1e-9));
    });

    test('优先使用 responseModelId 并跳过无 cost 条目', () {
      final est = estimateRequestCost(
        record(
          requestedModelId: 'custom-alias',
          responseModelId: 'claude-sonnet-4-6',
          usage: const TokenUsage(promptTokens: 100000, outputTokens: 10000),
        ),
        catalog: catalog,
        presetId: 'custom',
      );
      expect(est.status, CostEstimateStatus.estimated);
      expect(est.matchedProviderId, 'anthropic');
      expect(est.totalUsd, closeTo(0.3 + 0.15, 1e-9));
    });

    test('免费模型准确估算为 0 且格式化为 \$0.00', () {
      final est = estimateRequestCost(
        record(
          requestedModelId: 'gemma-free',
          usage: const TokenUsage(promptTokens: 50000, outputTokens: 5000),
        ),
        catalog: catalog,
        presetId: 'google',
      );
      expect(est.status, CostEstimateStatus.estimated);
      expect(est.totalUsd, 0.0);
      expect(formatUsdCost(est.totalUsd!), r'$0.00');
    });

    test('未知模型、缺失缓存单价或缺失用量时绝不伪装精确数值', () {
      expect(
        estimateRequestCost(
          record(
            requestedModelId: 'unknown-local-model',
            usage: const TokenUsage(promptTokens: 1000, outputTokens: 500),
          ),
          catalog: catalog,
        ).status,
        CostEstimateStatus.unknownPrice,
      );

      // 发生非零缓存读取但目录没有 cache_read 单价 -> unknownPrice
      expect(
        estimateRequestCost(
          record(
            requestedModelId: 'claude-no-cache-price',
            usage: const TokenUsage(
              promptTokens: 2000,
              uncachedInputTokens: 1000,
              cacheReadTokens: 1000,
              outputTokens: 500,
            ),
          ),
          catalog: catalog,
        ).status,
        CostEstimateStatus.unknownPrice,
      );

      // 用量缺失 -> missingUsage
      expect(
        estimateRequestCost(record(usage: null), catalog: catalog).status,
        CostEstimateStatus.missingUsage,
      );
      expect(
        estimateRequestCost(
          record(usage: const TokenUsage(promptTokens: 1000)),
          catalog: catalog,
        ).status,
        CostEstimateStatus.missingUsage,
      );
    });
  });

  group('summarizeRequestCosts 与格式化', () {
    test('汇总正确区分已估算、未知单价与缺失用量，且不计继承记录', () {
      final totals = RequestUsageTotals([
        record(
          id: 'r1',
          usage: const TokenUsage(promptTokens: 100000, outputTokens: 10000),
        ),
        record(
          id: 'r2',
          requestedModelId: 'unknown-model',
          usage: const TokenUsage(promptTokens: 100000, outputTokens: 10000),
        ),
        record(id: 'r3', status: ModelRequestStatus.running, usage: null),
        record(
          id: 'r-inherited',
          isInherited: true,
          usage: const TokenUsage(promptTokens: 999999, outputTokens: 999999),
        ),
      ]);
      final cost = summarizeRequestCosts(totals, catalog: catalog);
      expect(cost.requestCount, 3);
      expect(cost.pricedRequests, 1);
      expect(cost.unknownPriceRequests, 1);
      expect(cost.missingUsageRequests, 1);
      expect(cost.isComplete, isFalse);
      expect(cost.totalUsd, closeTo(0.45, 1e-9));
    });

    test('formatUsdCost 在极小、中等、大额各量级表现清晰', () {
      expect(formatUsdCost(0), r'$0.00');
      expect(formatUsdCost(0.00002), r'< $0.0001');
      expect(formatUsdCost(0.00184), r'$0.0018');
      expect(formatUsdCost(0.0426), r'$0.043');
      expect(formatUsdCost(1.256), r'$1.26');
      expect(formatUsdCost(double.nan), '未知');
    });
  });
}
