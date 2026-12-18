import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/provider_gateway.dart';

/// 未知自定义网关开启原生搜索时弹出选择具体的搜索协议。
Future<NativeSearchStrategy?> showNativeSearchStrategySheet({
  required BuildContext context,
  required ApiProtocol protocol,
  NativeSearchStrategy? selected,
}) {
  final options = supportedNativeSearchStrategies(protocol)
      .where((s) => s != NativeSearchStrategy.auto)
      .toList();
  return showAppOptionSheet<NativeSearchStrategy>(
    context: context,
    builder: (context) {
      final qy = context.qy;
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '选择原生搜索方式',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: QiaoyueIcon(
                        QiaoyueIcons.close,
                        size: 18,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              const QiaoyueDashedDivider(),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  itemCount: options.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (context, index) {
                    final strategy = options[index];
                    final isSelected = strategy == selected;
                    return InkWell(
                      key: ValueKey('native-search-option-${strategy.name}'),
                      onTap: () => Navigator.of(context).pop(strategy),
                      borderRadius: AppRadius.innerAll,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected ? qy.sel : Colors.transparent,
                          borderRadius: AppRadius.innerAll,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                strategy.optionLabel,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 20 / 14,
                                  fontWeight: isSelected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                            if (isSelected) ...[
                              const SizedBox(width: 8),
                              QiaoyueIcon(
                                QiaoyueIcons.confirm,
                                size: 16,
                                color: qy.accent,
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 服务商编辑页的「原生搜索」分区。
class ProviderNativeSearchSection extends StatelessWidget {
  const ProviderNativeSearchSection({
    required this.protocol,
    required this.presetId,
    required this.baseUrl,
    required this.config,
    required this.enabled,
    required this.onChanged,
    super.key,
  });

  final ApiProtocol protocol;
  final String presetId;
  final String baseUrl;
  final ProviderNativeSearchConfig config;
  final bool enabled;
  final ValueChanged<ProviderNativeSearchConfig> onChanged;

  static const _maxUsesOptions = <int, String>{
    1: '1',
    3: '3',
    5: '5',
    8: '8',
    10: '10',
    15: '15',
    20: '20',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final supported = supportedNativeSearchStrategies(protocol);
    final selectedStrategy = supported.contains(config.strategy)
        ? config.strategy
        : NativeSearchStrategy.auto;
    final inferred = inferNativeSearchStrategy(
      protocol: protocol,
      presetId: presetId,
      baseUrl: baseUrl,
    );
    final effectiveStrategy = selectedStrategy == NativeSearchStrategy.auto
        ? inferred
        : selectedStrategy;
    final autoLabel = inferred != null
        ? '自动（${inferred.shortLabel}）'
        : '自动（需手动指定）';

    final strategyOptions = <NativeSearchStrategy, String>{
      for (final item in supported)
        item: item == NativeSearchStrategy.auto ? autoLabel : item.optionLabel,
    };

    final maxUsesValue = _maxUsesOptions.containsKey(config.maxUses)
        ? config.maxUses
        : 5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '原生搜索'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              child: Row(
                children: [
                  QiaoyueIcon(
                    QiaoyueIcons.webSearch,
                    size: 18,
                    color: config.enabled ? qy.accent : qy.ink2,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '使用供应商原生搜索',
                          style: TextStyle(
                            fontSize: 15,
                            height: 21 / 15,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                        if (effectiveStrategy != null)
                          Text(
                            config.enabled
                                ? '替换内置搜索 · ${effectiveStrategy.shortLabel}'
                                : '默认策略 · ${effectiveStrategy.shortLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 18 / 12.5,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppElasticSwitch(
                    key: const ValueKey('provider-edit-native-search-switch'),
                    value: config.enabled,
                    onChanged: enabled
                        ? (value) => onChanged(config.copyWith(enabled: value))
                        : null,
                  ),
                ],
              ),
            ),
            if (config.enabled) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const QiaoyueFieldLabel('搜索协议'),
                    AppDropdown<NativeSearchStrategy>(
                      key: const ValueKey(
                        'provider-native-search-strategy-dropdown',
                      ),
                      label: '搜索协议',
                      value: selectedStrategy,
                      options: strategyOptions,
                      onChanged: enabled
                          ? (value) {
                              if (value == config.strategy) return;
                              onChanged(config.copyWith(strategy: value));
                            }
                          : null,
                    ),
                    if (effectiveStrategy == null) ...[
                      const SizedBox(height: 10),
                      const QiaoyueStatusBanner(
                        icon: QiaoyueIcons.error,
                        title: '自定义网关无法自动识别，请选择上方搜索协议后生效',
                        tone: QiaoyuePillTone.warning,
                      ),
                    ],
                    if (effectiveStrategy ==
                            NativeSearchStrategy.openaiResponses ||
                        effectiveStrategy ==
                            NativeSearchStrategy.codexStandaloneSearch) ...[
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('网络访问模式'),
                      AppDropdown<NativeSearchAccessMode>(
                        key: const ValueKey(
                          'provider-native-search-access-dropdown',
                        ),
                        label: '网络访问模式',
                        value: config.accessMode,
                        options: {
                          for (final mode in NativeSearchAccessMode.values)
                            mode: mode.label,
                        },
                        onChanged: enabled
                            ? (value) {
                                if (value == config.accessMode) return;
                                onChanged(config.copyWith(accessMode: value));
                              }
                            : null,
                      ),
                    ],
                    if (effectiveStrategy ==
                            NativeSearchStrategy.openaiResponses ||
                        effectiveStrategy ==
                            NativeSearchStrategy.codexStandaloneSearch ||
                        effectiveStrategy ==
                            NativeSearchStrategy.openaiChatWebSearch) ...[
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('检索上下文量'),
                      AppDropdown<NativeSearchContextSize>(
                        key: const ValueKey(
                          'provider-native-search-context-dropdown',
                        ),
                        label: '检索上下文量',
                        value: config.contextSize,
                        options: {
                          for (final size in NativeSearchContextSize.values)
                            size: size.label,
                        },
                        onChanged: enabled
                            ? (value) {
                                if (value == config.contextSize) return;
                                onChanged(config.copyWith(contextSize: value));
                              }
                            : null,
                      ),
                    ],
                    if (effectiveStrategy ==
                            NativeSearchStrategy.anthropicWebSearch ||
                        effectiveStrategy ==
                            NativeSearchStrategy.openRouterWeb) ...[
                      const SizedBox(height: 12),
                      QiaoyueFieldLabel(
                        effectiveStrategy == NativeSearchStrategy.openRouterWeb
                            ? '最大返回来源数'
                            : '单轮最多搜索次数',
                      ),
                      AppDropdown<int>(
                        key: const ValueKey(
                          'provider-native-search-max-uses-dropdown',
                        ),
                        label:
                            effectiveStrategy ==
                                NativeSearchStrategy.openRouterWeb
                            ? '最大返回来源数'
                            : '单轮最多搜索次数',
                        value: maxUsesValue,
                        options: _maxUsesOptions,
                        onChanged: enabled
                            ? (value) {
                                if (value == config.maxUses) return;
                                onChanged(config.copyWith(maxUses: value));
                              }
                            : null,
                      ),
                    ],
                    if (effectiveStrategy ==
                        NativeSearchStrategy.qwenEnableSearch) ...[
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('百炼搜索策略'),
                      AppDropdown<QwenSearchStrategy>(
                        key: const ValueKey(
                          'provider-native-search-qwen-strategy-dropdown',
                        ),
                        label: '百炼搜索策略',
                        value: config.qwenStrategy,
                        options: {
                          for (final item in QwenSearchStrategy.values)
                            item: item.label,
                        },
                        onChanged: enabled
                            ? (value) {
                                if (value == config.qwenStrategy) return;
                                onChanged(config.copyWith(qwenStrategy: value));
                              }
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
              if (effectiveStrategy == NativeSearchStrategy.xaiLiveSearch &&
                  protocol == ApiProtocol.openaiResponses)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '同时启用 X 搜索（x_search）',
                          style: TextStyle(fontSize: 14, color: qy.ink),
                        ),
                      ),
                      AppElasticSwitch(
                        key: const ValueKey(
                          'provider-native-search-xsearch-switch',
                        ),
                        value: config.includeXSearch,
                        onChanged: enabled
                            ? (value) => onChanged(
                                config.copyWith(includeXSearch: value),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ],
    );
  }
}
