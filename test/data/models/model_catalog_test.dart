import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/model_catalog.dart';

/// 目录精简、查找与优先级解析：用户手填始终优先，未编目走本地默认。
void main() {
  final apiJson = <String, dynamic>{
    'anthropic': {
      'id': 'anthropic',
      'models': {
        'claude-haiku-4-5': {
          'id': 'claude-haiku-4-5',
          'limit': {'context': 200000, 'output': 64000},
        },
        'claude-no-limit': {'id': 'claude-no-limit'},
      },
    },
    'openrouter': {
      'id': 'openrouter',
      'models': {
        'openai/gpt-5': {
          'limit': {'context': 400000, 'output': 128000},
        },
        'azure/gpt-5': {
          'limit': {'context': 272000, 'output': 64000},
        },
      },
    },
    // 非内置预设的服务商（如 deepinfra）同样保留有效上限，支持跨服务商匹配。
    'deepinfra': {
      'models': {
        'tencent/Hy3': {
          'limit': {'context': 131072, 'output': 8192},
        },
      },
    },
  };

  group('slimFromModelsDevJson', () {
    test('保留所有服务商中有有效上限的模型并丢弃无上限模型', () {
      final catalog = ModelCatalog.slimFromModelsDevJson(apiJson);
      expect(
        catalog.providers.keys,
        containsAll(['anthropic', 'openrouter', 'deepinfra']),
      );
      expect(
        catalog.providers['anthropic']!.keys,
        contains('claude-haiku-4-5'),
      );
      // 没有 limit 的模型不进目录，查找返回 null。
      expect(catalog.providers['anthropic']!.keys, hasLength(1));
      expect(catalog.lookup('anthropic', 'claude-no-limit'), isNull);
    });

    test('零、负数、非有限数和非数字不作为有效上限', () {
      for (final invalid in [
        0,
        -1,
        double.nan,
        double.infinity,
        '8192',
        null,
      ]) {
        final catalog = ModelCatalog.slimFromModelsDevJson({
          'openai': {
            'models': {
              'partial': {
                'limit': {'context': 200000, 'output': invalid},
              },
              'invalid': {
                'limit': {'context': invalid, 'output': invalid},
              },
            },
          },
        });
        expect(catalog.modelCount, 1);
        expect(catalog.lookup('openai', 'partial')?.contextWindow, 200000);
        expect(catalog.lookup('openai', 'partial')?.maxOutputTokens, isNull);
        expect(catalog.lookup('openai', 'invalid'), isNull);
      }
    });

    test('limit 字段数字容忍 double 编码', () {
      final catalog = ModelCatalog.slimFromModelsDevJson({
        'anthropic': {
          'models': {
            'x': {
              'limit': {'context': 200000.0, 'output': 64000.5},
            },
          },
        },
      });
      final entry = catalog.lookup('anthropic', 'x');
      expect(entry?.contextWindow, 200000);
      expect(entry?.maxOutputTokens, 64000);
    });
  });

  group('lookup', () {
    final catalog = ModelCatalog.slimFromModelsDevJson(apiJson);

    test('精确 id 命中', () {
      final entry = catalog.lookup('anthropic', 'claude-haiku-4-5');
      expect(entry?.contextWindow, 200000);
      expect(entry?.maxOutputTokens, 64000);
    });

    test('未映射 preset（custom / ollama）也可跨服务商按模型名匹配', () {
      expect(
        catalog.lookup('custom', 'claude-haiku-4-5')?.contextWindow,
        200000,
      );
      expect(
        catalog.lookup('ollama', 'claude-haiku-4-5')?.maxOutputTokens,
        64000,
      );
      expect(catalog.lookup('custom', 'Hy3')?.contextWindow, 131072);
    });

    test('裸 id 匹配命名空间目录条目', () {
      // openrouter 下 azure/gpt-5 与 openai/gpt-5 末段相同，
      // 按 key 排序取首个（azure/gpt-5），保证确定性。
      final entry = catalog.lookup('openrouter', 'gpt-5');
      expect(entry?.contextWindow, 272000);
    });

    test('命名空间 id 匹配裸目录条目', () {
      const namespaced = ModelCatalog(
        providers: {
          'alibaba': {'qwen3-max': ModelCatalogEntry(contextWindow: 262144)},
        },
      );
      expect(
        namespaced.lookup('qwen', 'dashscope/qwen3-max')?.contextWindow,
        262144,
      );
    });

    test('精确全 id 优先于末段匹配', () {
      const catalog = ModelCatalog(
        providers: {
          'openrouter': {
            'openai/gpt-5': ModelCatalogEntry(contextWindow: 400000),
            'gpt-5': ModelCatalogEntry(contextWindow: 999000),
          },
        },
      );
      expect(catalog.lookup('openrouter', 'gpt-5')?.contextWindow, 999000);
    });

    test('opencode 与 opencode-go 预设优先匹配各自目录条目', () {
      const catalog = ModelCatalog(
        providers: {
          'anthropic': {
            'claude-haiku-5-5': ModelCatalogEntry(contextWindow: 200000),
          },
          'opencode': {
            'claude-haiku-5-5': ModelCatalogEntry(contextWindow: 1000000),
          },
          'opencode-go': {
            'claude-haiku-5-5': ModelCatalogEntry(contextWindow: 500000),
          },
        },
      );
      expect(
        catalog.lookup('opencode', 'claude-haiku-5-5')?.contextWindow,
        1000000,
      );
      expect(
        catalog.lookup('opencode-go', 'claude-haiku-5-5')?.contextWindow,
        500000,
      );
    });

    test('未知模型返回 null', () {
      expect(catalog.lookup('anthropic', 'nonexistent-model'), isNull);
    });
  });

  group('toJson/tryParse 往返', () {
    test('完整往返', () {
      final fetchedAt = DateTime.utc(2026, 9, 23, 12);
      final catalog = ModelCatalog.slimFromModelsDevJson(
        apiJson,
        fetchedAt: fetchedAt,
      );
      final parsed = ModelCatalog.tryParse(jsonEncode(catalog.toJson()));
      expect(parsed, isNotNull);
      expect(parsed!.fetchedAt, fetchedAt);
      expect(parsed.providers.keys, catalog.providers.keys);
      expect(
        parsed.lookup('anthropic', 'claude-haiku-4-5')?.contextWindow,
        200000,
      );
    });

    test('内置快照无 fetchedAt', () {
      final catalog = ModelCatalog.slimFromModelsDevJson(apiJson);
      final parsed = ModelCatalog.tryParse(jsonEncode(catalog.toJson()));
      expect(parsed?.fetchedAt, isNull);
    });

    test('损坏输入返回 null', () {
      expect(ModelCatalog.tryParse('not json'), isNull);
      expect(ModelCatalog.tryParse('{"v":1,"providers":{}}'), isNull);
      expect(
        ModelCatalog.tryParse(
          '{"v":1,"providers":{"openai":{"x":{"c":0,"o":-1}}}}',
        ),
        isNull,
      );
      expect(
        ModelCatalog.tryParse(
          jsonEncode({
            ...ModelCatalog.slimFromModelsDevJson(apiJson).toJson(),
            'fetchedAt': 'corrupt',
          }),
        ),
        isNull,
      );
      expect(ModelCatalog.tryParse('{"v":2,"providers":{}}'), isNull);
      expect(
        ModelCatalog.tryParse(
          '{"v":3,"providers":{"openai":{"gpt-5":{"c":400000}}}}',
        ),
        isNull,
      );
      expect(
        ModelCatalog.tryParse(
          '{"v":4,"providers":{"openai":{"gpt-5":{"c":400000}}}}',
        ),
        isNull,
      );
      expect(ModelCatalog.tryParse('{"v":1}'), isNull);
      expect(ModelCatalog.tryParse('[1,2]'), isNull);
      expect(
        ModelCatalog.tryParse('{"v":1,"providers":{"a":{"b":"x"}}}'),
        isNull,
      );
    });
  });

  group('resolveContextLimits', () {
    final catalog = ModelCatalog.slimFromModelsDevJson(apiJson);

    test('用户手填窗口优先，目录输出上限仍可用于预留', () {
      final resolved = resolveContextLimits(
        presetId: 'anthropic',
        modelId: 'claude-haiku-4-5',
        userContextWindow: 65536,
        userMaxOutputTokens: null,
        catalog: catalog,
      );
      expect(resolved.contextWindow, 65536);
      expect(resolved.source, ContextWindowSource.user);
      expect(resolved.catalogMaxOutputTokens, 64000);
    });

    test('目录命中时窗口与输出上限都来自目录', () {
      final resolved = resolveContextLimits(
        presetId: 'anthropic',
        modelId: 'claude-haiku-4-5',
        userContextWindow: null,
        userMaxOutputTokens: null,
        catalog: catalog,
      );
      expect(resolved.contextWindow, 200000);
      expect(resolved.source, ContextWindowSource.catalog);
      expect(resolved.catalogMaxOutputTokens, 64000);
    });

    test('用户已设输出上限时不携带目录输出上限', () {
      final resolved = resolveContextLimits(
        presetId: 'anthropic',
        modelId: 'claude-haiku-4-5',
        userContextWindow: null,
        userMaxOutputTokens: 8192,
        catalog: catalog,
      );
      expect(resolved.contextWindow, 200000);
      expect(resolved.catalogMaxOutputTokens, isNull);
    });

    test('未编目走本地默认 128000', () {
      final resolved = resolveContextLimits(
        presetId: 'custom',
        modelId: 'whatever',
        userContextWindow: null,
        userMaxOutputTokens: null,
        catalog: catalog,
      );
      expect(resolved.contextWindow, ModelCatalog.localDefaultWindow);
      expect(resolved.source, ContextWindowSource.localDefault);
      expect(resolved.catalogMaxOutputTokens, isNull);
    });

    test('目录只有输出上限时窗口走默认、预留仍用目录', () {
      const catalog = ModelCatalog(
        providers: {
          'groq': {'llama-x': ModelCatalogEntry(maxOutputTokens: 16384)},
        },
      );
      final resolved = resolveContextLimits(
        presetId: 'groq',
        modelId: 'llama-x',
        userContextWindow: null,
        userMaxOutputTokens: null,
        catalog: catalog,
      );
      expect(resolved.contextWindow, ModelCatalog.localDefaultWindow);
      expect(resolved.source, ContextWindowSource.localDefault);
      expect(resolved.catalogMaxOutputTokens, 16384);
    });
  });

  group('modalities.input 输入多模态解析与查找', () {
    test('解析 image/audio/video/纯文本 并通过 v5 位掩码无损往返', () {
      final catalog = ModelCatalog.slimFromModelsDevJson({
        'google': {
          'models': {
            'gemini-2.5-pro': {
              'modalities': {
                'input': ['text', 'image', 'audio', 'video', 'pdf'],
              },
            },
          },
        },
        'openai': {
          'models': {
            'gpt-6.3-astra': {
              'modalities': {
                'input': ['text', 'image', 'audio'],
              },
            },
          },
        },
        'deepseek': {
          'models': {
            'deepseek-v4-pro': {
              'modalities': {
                'input': ['text'],
              },
            },
            'no-modalities': {
              'limit': {'context': 64000},
            },
          },
        },
      });

      final roundTripped = ModelCatalog.tryParse(jsonEncode(catalog.toJson()));
      expect(roundTripped, isNotNull);

      expect(
        roundTripped!.lookupInputModalities('google', 'gemini-2.5-pro'),
        const ModelInputModalities(image: true, audio: true, video: true),
      );
      expect(
        roundTripped.lookupInputModalities('openai', 'gpt-6.3-astra'),
        const ModelInputModalities(image: true, audio: true, video: false),
      );
      expect(
        roundTripped.lookupInputModalities('deepseek', 'deepseek-v4-pro'),
        const ModelInputModalities(image: false, audio: false, video: false),
      );
      expect(
        roundTripped.lookupInputModalities('deepseek', 'no-modalities'),
        isNull,
      );
      // 跨预设回退（custom / openrouter 可匹配同名模型）
      expect(
        roundTripped.lookupInputModalities('custom', 'gemini-2.5-pro'),
        const ModelInputModalities(image: true, audio: true, video: true),
      );
    });

    test('内置 assets/models_catalog.json 符合 v5 格式并包含常见模型多模态定义', () {
      final raw = File('assets/models_catalog.json').readAsStringSync();
      final catalog = ModelCatalog.tryParse(raw);
      expect(catalog, isNotNull);
      expect(
        catalog!.lookupInputModalities('google', 'gemini-2.5-pro'),
        const ModelInputModalities(image: true, audio: true, video: true),
      );
      expect(
        catalog.lookupInputModalities('openai', 'gpt-6.3-astra'),
        const ModelInputModalities(image: true, audio: true, video: false),
      );
      expect(
        catalog.lookupInputModalities('deepseek', 'deepseek-v4-pro'),
        const ModelInputModalities(image: false, audio: false, video: false),
      );
      // 跨预设回退（custom）优先原厂目录而非按字母序落入 302ai / abacus 等聚合商
      expect(
        catalog.lookupInputModalities('custom', 'gemini-2.5-pro'),
        const ModelInputModalities(image: true, audio: true, video: true),
      );
      expect(
        catalog.lookupInputModalities('custom', 'gpt-6.3-astra'),
        const ModelInputModalities(image: true, audio: true, video: false),
      );
      expect(
        catalog.lookupSupportsReasoning('custom', 'gemini-2.5-pro'),
        isTrue,
      );
    });
  });
}
