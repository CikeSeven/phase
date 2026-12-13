import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';

void main() {
  const fixture = ModelCatalog(
    providers: {
      'openrouter': {
        'z/chat': ModelCatalogEntry(contextWindow: 111),
        'x/chat': ModelCatalogEntry(
          contextWindow: 222,
          cost: ModelCostSpec(input: 1, output: 2),
        ),
      },
      'z': {
        'org/team/chat': ModelCatalogEntry(contextWindow: 333),
        'a/chat': ModelCatalogEntry(
          contextWindow: 444,
          cost: ModelCostSpec(input: 3, output: 4),
        ),
      },
      'a': {
        'a/chat': ModelCatalogEntry(
          contextWindow: 555,
          cost: ModelCostSpec(input: 5, output: 6),
        ),
      },
    },
  );

  test('同名候选按精确 ID、预设、模型名、服务商稳定排序，费用只用有价项', () {
    final snapshot = ModelCatalog.tryParse(jsonEncode(fixture.toJson()))!;
    for (final catalog in [fixture, snapshot]) {
      expect(
        catalog.lookup('openrouter', ' org/team/chat ')?.contextWindow,
        333,
      );
      expect(catalog.lookup('openrouter', 'z/chat')?.contextWindow, 111);
      expect(catalog.lookup('openrouter', 'other/chat')?.contextWindow, 222);
      expect(catalog.lookup('custom', 'chat')?.contextWindow, 555);
      expect(catalog.lookup('custom', 'org/team/'), isNull);
      expect(catalog.lookup('custom', 'CHAT'), isNull);
      final price = catalog.lookupCostMatch(
        presetId: 'openrouter',
        requestedModelId: 'a/chat',
        responseModelId: 'z/chat',
      );
      expect(price?.modelId, 'x/chat');
      expect(price?.cost.input, 1);
      final fallback = catalog.lookupCostMatch(
        presetId: 'openrouter',
        requestedModelId: 'a/chat',
        responseModelId: 'not-found',
      );
      expect(fallback?.providerId, 'a');
      expect(fallback?.cost.input, 5);
    }
  });

  test('快照只读且重新解析后不复用旧目录命中和未命中结果', () {
    final initial = ModelCatalog.tryParse(jsonEncode(fixture.toJson()))!;
    expect(initial.lookup('custom', 'chat')?.contextWindow, 555);
    expect(initial.lookup('custom', 'new'), isNull);
    expect(() => initial.providers['a']!.clear(), throwsUnsupportedError);
    expect(() => initial.providers.clear(), throwsUnsupportedError);
    final updated = ModelCatalog.slimFromModelsDevJson({
      'a': {
        'models': {
          'a/chat': {
            'limit': {'context': 666},
          },
          'new': {
            'limit': {'context': 777},
          },
        },
      },
    });
    expect(updated.lookup('custom', 'chat')?.contextWindow, 666);
    expect(updated.lookup('custom', 'new')?.contextWindow, 777);
    expect(initial.lookup('custom', 'chat')?.contextWindow, 555);
  });
}
