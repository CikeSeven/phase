import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/reasoning_effort.dart';

void main() {
  group('位掩码编解码与 resolveSupportedReasoningEfforts', () {
    test('6-bit 位掩码编解码覆盖空集合、全集、任意子集与非法值', () {
      expect(encodeReasoningEffortsMask(const []), 0);
      expect(decodeReasoningEffortsMask(0), const <ReasoningEffort>[]);
      expect(encodeReasoningEffortsMask(ReasoningEffort.values), 63);
      expect(decodeReasoningEffortsMask(63), ReasoningEffort.values);

      const subset = [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ];
      final mask = encodeReasoningEffortsMask(subset);
      expect(mask, 14);
      expect(decodeReasoningEffortsMask(mask), subset);

      expect(decodeReasoningEffortsMask(null), isNull);
      expect(decodeReasoningEffortsMask(-1), isNull);
      expect(decodeReasoningEffortsMask(64), isNull);
      expect(decodeReasoningEffortsMask('14'), isNull);
    });

    test('优先级：用户自定义 > models.dev 目录 > 本地统一默认（全部档位）', () {
      const catalogRange = [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ];
      const userRange = [ReasoningEffort.off, ReasoningEffort.medium];

      expect(
        resolveSupportedReasoningEfforts(
          supportsReasoning: false,
          configuredEfforts: userRange,
          catalogEfforts: catalogRange,
        ),
        isEmpty,
      );
      expect(
        resolveSupportedReasoningEfforts(
          supportsReasoning: true,
          configuredEfforts: userRange,
          catalogEfforts: catalogRange,
        ),
        userRange,
      );
      expect(
        resolveSupportedReasoningEfforts(
          supportsReasoning: true,
          catalogEfforts: catalogRange,
        ),
        catalogRange,
      );
      // 目录为空列表或未编目时，只要用户开启推理，回退全部档位而非阻塞选择。
      expect(
        resolveSupportedReasoningEfforts(
          supportsReasoning: true,
          catalogEfforts: const [],
        ),
        ReasoningEffort.values,
      );
      expect(
        resolveSupportedReasoningEfforts(supportsReasoning: true),
        ReasoningEffort.values,
      );
    });
  });

  group('parseModelsDevReasoningEfforts 与目录查找', () {
    test('覆盖 models.dev 全部 reasoning / reasoning_options 组合', () {
      // 1. reasoning: false → 明确非推理模型（空列表）
      expect(parseModelsDevReasoningEfforts({'reasoning': false}), isEmpty);

      // 2. 仅 effort（不含 none → 无 off）
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {
              'type': 'effort',
              'values': ['minimal', 'low', 'medium', 'high', 'default'],
            },
          ],
        }),
        const [
          ReasoningEffort.low,
          ReasoningEffort.medium,
          ReasoningEffort.high,
        ],
      );

      // 3. effort 含 none → 含 off
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {
              'type': 'effort',
              'values': ['none', 'low', 'medium', 'high', 'xhigh'],
            },
          ],
        }),
        const [
          ReasoningEffort.off,
          ReasoningEffort.low,
          ReasoningEffort.medium,
          ReasoningEffort.high,
          ReasoningEffort.xhigh,
        ],
      );

      // 4. effort + toggle → 补充 off
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {'type': 'toggle'},
            {
              'type': 'effort',
              'values': ['low', 'medium', 'high', 'max'],
            },
          ],
        }),
        const [
          ReasoningEffort.off,
          ReasoningEffort.low,
          ReasoningEffort.medium,
          ReasoningEffort.high,
          ReasoningEffort.max,
        ],
      );

      // 5. 仅 budget_tokens：min > 0 不含 off，min == 0 含 off
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {'type': 'budget_tokens', 'min': 128, 'max': 32768},
          ],
        }),
        ReasoningEffort.levels,
      );
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {'type': 'budget_tokens', 'min': 0, 'max': 24576},
          ],
        }),
        ReasoningEffort.values,
      );

      // 6. budget_tokens + toggle → 含 off + levels
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {'type': 'toggle'},
            {'type': 'budget_tokens', 'min': 1024, 'max': 32768},
          ],
        }),
        ReasoningEffort.values,
      );

      // 7. 仅 toggle → [off, medium]（避免低档在 qwen 等协议被映射为关闭）
      expect(
        parseModelsDevReasoningEfforts({
          'reasoning': true,
          'reasoning_options': [
            {'type': 'toggle'},
          ],
        }),
        const [ReasoningEffort.off, ReasoningEffort.medium],
      );

      // 8. reasoning: true 但无 reasoning_options → null（回退全档）
      expect(parseModelsDevReasoningEfforts({'reasoning': true}), isNull);
    });

    test('目录查找支持预设优先、跨服务商同名回退、非推理识别与 JSON 往返', () {
      final catalog = ModelCatalog.slimFromModelsDevJson({
        'openai': {
          'models': {
            'gpt-4.1': {
              'reasoning': false,
              'limit': {'context': 1047576, 'output': 32768},
            },
            'gpt-5.4': {
              'reasoning': true,
              'reasoning_options': [
                {
                  'type': 'effort',
                  'values': ['none', 'low', 'medium', 'high', 'xhigh'],
                },
              ],
              'limit': {'context': 1050000, 'output': 128000},
            },
          },
        },
        'azure': {
          'models': {
            'gpt-5': {
              'reasoning': true,
              'reasoning_options': [
                {
                  'type': 'effort',
                  'values': ['low', 'medium', 'high'],
                },
              ],
              'limit': {'context': 400000, 'output': 128000},
            },
          },
        },
        'deepseek': {
          'models': {
            'deepseek-reasoner': {
              'reasoning': true,
              'limit': {'context': 128000, 'output': 64000},
            },
          },
        },
      });

      final roundTrip = ModelCatalog.tryParse(jsonEncode(catalog.toJson()))!;
      expect(roundTrip.lookupReasoningEfforts('openai', 'gpt-5'), const [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ]);
      expect(roundTrip.lookupReasoningEfforts('openai', 'gpt-5.4'), const [
        ReasoningEffort.off,
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
        ReasoningEffort.xhigh,
      ]);
      expect(roundTrip.lookupReasoningEfforts('openai', 'gpt-4.1'), isNull);
      expect(roundTrip.lookupSupportsReasoning('openai', 'gpt-4.1'), isFalse);
      expect(roundTrip.lookupSupportsReasoning('openai', 'gpt-5'), isTrue);
      expect(
        roundTrip.lookupReasoningEfforts('deepseek', 'deepseek-reasoner'),
        isNull,
      );
      expect(
        roundTrip.lookupSupportsReasoning('deepseek', 'deepseek-reasoner'),
        isNull,
      );
    });
  });

  group('clampReasoningEffort 与序列化', () {
    test('不支持 off 的模型遇到 off 自动落到最低支持档位，越界高档位向内收敛', () {
      const range = [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
        ReasoningEffort.xhigh,
      ];
      expect(
        clampReasoningEffort(ReasoningEffort.off, range),
        ReasoningEffort.low,
      );
      expect(
        clampReasoningEffort(ReasoningEffort.max, range),
        ReasoningEffort.xhigh,
      );
      expect(
        clampReasoningEffort(ReasoningEffort.high, range),
        ReasoningEffort.high,
      );
      // 等距时取偏低一档。
      expect(
        clampReasoningEffort(ReasoningEffort.medium, const [
          ReasoningEffort.low,
          ReasoningEffort.high,
        ]),
        ReasoningEffort.low,
      );
      // 空列表（不支持推理）统一归零 off。
      expect(
        clampReasoningEffort(ReasoningEffort.high, const []),
        ReasoningEffort.off,
      );
    });

    test('ProfileModel 序列化保留自定义推理范围并在未配置时按目录/全档回退', () {
      const gptCustom = ProfileModel(
        id: 'gpt-5',
        supportsReasoning: true,
        reasoningEfforts: [ReasoningEffort.medium, ReasoningEffort.high],
      );
      final encoded = gptCustom.toJson();
      expect(encoded['reasoningEfforts'], const ['medium', 'high']);
      final decoded = ProfileModel.fromJson(encoded);
      expect(decoded.reasoningEfforts, const [
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ]);
      expect(
        decoded.effectiveReasoningEfforts(
          catalogEfforts: const [
            ReasoningEffort.low,
            ReasoningEffort.medium,
            ReasoningEffort.high,
          ],
        ),
        const [ReasoningEffort.medium, ReasoningEffort.high],
      );

      final cleared = decoded.withSettings(clearReasoningEfforts: true);
      expect(cleared.reasoningEfforts, isNull);
      expect(
        cleared.effectiveReasoningEfforts(
          catalogEfforts: const [
            ReasoningEffort.low,
            ReasoningEffort.medium,
            ReasoningEffort.high,
          ],
        ),
        const [
          ReasoningEffort.low,
          ReasoningEffort.medium,
          ReasoningEffort.high,
        ],
      );
      expect(cleared.effectiveReasoningEfforts(), ReasoningEffort.values);

      // 非法或空列表反序列化规约为 null。
      final invalid = ProfileModel.fromJson(const {
        'id': 'gpt-5',
        'supportsReasoning': true,
        'reasoningEfforts': ['unknown'],
      });
      expect(invalid.reasoningEfforts, isNull);
    });

    test('formatReasoningEffortsSummary 覆盖单档、连续区间与非连续组合', () {
      expect(formatReasoningEffortsSummary(const []), '');
      expect(
        formatReasoningEffortsSummary(const [ReasoningEffort.medium]),
        '中',
      );
      expect(
        formatReasoningEffortsSummary(const [
          ReasoningEffort.low,
          ReasoningEffort.medium,
          ReasoningEffort.high,
          ReasoningEffort.xhigh,
        ]),
        '低–超高',
      );
      expect(formatReasoningEffortsSummary(ReasoningEffort.values), '关–最高');
      expect(
        formatReasoningEffortsSummary(const [
          ReasoningEffort.off,
          ReasoningEffort.medium,
          ReasoningEffort.max,
        ]),
        '关/中/最高',
      );
    });
  });
}
