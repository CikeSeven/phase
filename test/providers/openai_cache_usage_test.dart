import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/providers/openai_cache_routing.dart';
import 'package:phase/providers/openai_completions/sse_decoder.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';
import 'package:phase/providers/usage_decoder.dart';

ModelRequestRecord _record(
  TokenUsage usage,
  ApiProtocol protocol,
  String model,
) => ModelRequestRecord(
  id: 'r',
  conversationId: 'c',
  profileId: 'p',
  protocol: protocol.name,
  requestedModelId: model,
  startedAt: DateTime(2026),
  createdAt: DateTime(2026),
  status: ModelRequestStatus.completed,
  usage: usage,
);

void main() {
  for (final protocol in [
    ApiProtocol.openaiCompletions,
    ApiProtocol.openaiResponses,
  ]) {
    final responses = protocol == ApiProtocol.openaiResponses;
    final input = responses ? 'input_tokens' : 'prompt_tokens';
    final details = '${input}_details';
    for (final rust in [false, true]) {
      test(
        '${rust ? "Rust" : "Dart"} ${protocol.name} 读写冲突不计命中率，仅修订写入即可恢复',
        () async {
          final bad = {
            input: 100,
            details: {
              'cached_tokens': 80,
              'cache_write_tokens': 50,
              if (responses)
                'cache_write_tokens_details': {
                  'ttl_30m_tokens': 20,
                  'ttl_12h_tokens': 30,
                },
            },
          };
          final patch = {
            details: {'cache_write_tokens': 15},
          };
          final events = responses
              ? [
                  {
                    'type': 'response.in_progress',
                    'response': {'usage': bad},
                  },
                  {
                    'type': 'response.completed',
                    'response': {'usage': patch},
                  },
                ]
              : [
                  {'usage': bad},
                  {'usage': patch},
                ];
          final bytes = utf8.encode(
            events.map((e) => 'data: ${jsonEncode(e)}\n\n').join(),
          );
          final decode = responses
              ? ResponsesSseDecoder.decode
              : OpenAiSseDecoder.decode;
          final chunks = rust
              ? PhaseNetClient.decodeSseBytes(protocol, bytes)
              : await decode(Stream.value(bytes)).toList();
          final snapshots = chunks
              .whereType<UsageChunk>()
              .map((c) => c.usage)
              .toList();
          expect(snapshots, hasLength(2));
          final conflict = snapshots.first;
          expect(conflict.promptTokens, 100);
          expect(conflict.invalidFields, {
            UsageField.cacheReadTokens,
            UsageField.cacheWriteTokens,
          });
          expect(conflict.cacheReadTokens, isNull);
          expect(conflict.cacheWriteTokens, isNull);
          expect(conflict.cacheWrite30mTokens, isNull);
          expect(conflict.cacheWrite12hTokens, isNull);
          expect(conflict.uncachedInputTokens, isNull);
          final totals = RequestUsageTotals([
            _record(TokenUsage.fromJson(conflict.toJson()), protocol, 'm'),
          ]);
          expect(totals.cacheRequests, isEmpty);
          expect(totals.cacheHitRate, isNull);
          expect(totals.completeCacheCoverage, isFalse);
          final fixed = snapshots.last;
          expect(fixed.invalidFields, isEmpty);
          expect(fixed.cacheReadTokens, 80);
          expect(fixed.cacheWriteTokens, 15);
          expect(fixed.uncachedInputTokens, 5);
          expect(fixed.cacheWrite30mTokens, isNull);
          expect(fixed.cacheWrite12hTokens, isNull);
          final revised = RequestUsageTotals([
            ...totals.requests,
            _record(fixed, protocol, 'm'),
          ]);
          expect(revised.cacheHitRate, 0.8);
          expect(revised.completeCacheCoverage, isTrue);
        },
      );
    }
  }

  for (final (model, cost, shortPrice, longPrice) in const [
    (
      'gpt-6-luna',
      ModelCostSpec(input: 0.1, output: 0.5, cacheRead: 0.01),
      0.125,
      0.25,
    ),
    (
      'gpt-6-sol',
      ModelCostSpec(input: 2, output: 10, cacheRead: 0.2),
      2.5,
      5.0,
    ),
  ]) {
    test('$model 漏报写入时不推导普通输入，分桶齐全后按对应写价估算', () async {
      const protocol = ApiProtocol.openaiResponses;
      final catalog = ModelCatalog(
        providers: {
          'openai': {
            model: ModelCatalogEntry(
              contextWindow: 100000,
              maxOutputTokens: 10000,
              cost: cost,
            ),
          },
        },
      );
      final decoder = UsageDecoder(protocol);
      final missing = decoder.add({
        'input_tokens': 5000,
        'output_tokens': 10,
        'input_tokens_details': {'cached_tokens': 1000},
      })!;
      final full = decoder.add({
        'input_tokens_details': {
          'cache_write_tokens': 3000,
          'cache_write_tokens_details': {
            'ttl_30m_tokens': 1000,
            'ttl_12h_tokens': 2000,
          },
        },
      })!;
      final usage = await normalizeOpenAiUsage(
        Stream.fromIterable([
          UsageChunk(usage: missing),
          UsageChunk(usage: full),
        ]),
        model,
      ).map((c) => (c as UsageChunk).usage).toList();
      expect(usage.first.uncachedInputTokens, isNull);
      expect(usage.first.cacheReadTokens, 1000);
      expect(
        estimateRequestCost(
          _record(missing, protocol, model),
          catalog: catalog,
        ).status,
        CostEstimateStatus.missingUsage,
      );
      expect(usage.last.uncachedInputTokens, 1000);
      final estimate = estimateRequestCost(
        _record(usage.last, protocol, model),
        catalog: catalog,
      );
      expect(estimate.status, CostEstimateStatus.estimated);
      expect(
        estimate.cacheWriteUsd,
        closeTo((1000 * shortPrice + 2000 * longPrice) / 1000000, 1e-12),
      );
    });
  }
}
