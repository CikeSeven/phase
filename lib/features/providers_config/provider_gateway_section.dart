import 'package:flutter/material.dart';

import '../../../core/widgets/app_dropdown.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/provider_gateway.dart';
import '../../core/widgets/icons/icons.dart';

String anthropicCacheRetentionLabel(AnthropicCacheRetention retention) =>
    switch (retention) {
      AnthropicCacheRetention.short => '5 分钟（默认）',
      AnthropicCacheRetention.long => '1 小时（扩展缓存）',
      AnthropicCacheRetention.none => '关闭',
    };

/// 服务商高级连接与多密钥分区：多 API Key 切换/轮询、代理、自定义加密请求头、请求超时、Anthropic 缓存策略。
class ProviderGatewaySection extends StatelessWidget {
  const ProviderGatewaySection({
    required this.protocol,
    required this.requiresApiKey,
    required this.gatewayConfig,
    required this.enabled,
    required this.onEditApiKeys,
    required this.onEditProxy,
    required this.onEditHeaders,
    required this.onEditTimeout,
    required this.onAnthropicCacheChanged,
    required this.onPromptCacheRoutingChanged,
    super.key,
  });

  final ApiProtocol protocol;
  final bool requiresApiKey;
  final ProviderGatewayConfig gatewayConfig;
  final bool enabled;
  final VoidCallback onEditApiKeys;
  final VoidCallback onEditProxy;
  final VoidCallback onEditHeaders;
  final VoidCallback onEditTimeout;
  final ValueChanged<PromptCacheRouting> onPromptCacheRoutingChanged;
  final ValueChanged<AnthropicCacheRetention> onAnthropicCacheChanged;

  String _apiKeysSubtitle() {
    final total = gatewayConfig.apiKeys.length;
    if (total == 0) return '单密钥模式 · 可添加多把密钥切换或轮询';
    final activeCount = gatewayConfig.enabledApiKeys.length;
    final modeLabel =
        gatewayConfig.apiKeyRotationMode == ApiKeyRotationMode.roundRobin
        ? '顺序轮询'
        : '手动指定';
    return '已启用 $activeCount / $total 把 · $modeLabel';
  }

  String _headersSubtitle() {
    final count = gatewayConfig.customHeaders.length;
    if (count == 0) return '未配置';
    return '已配置 $count 项（加密存储）';
  }

  Map<PromptCacheRouting, String> _cacheRoutingOptions() {
    if (protocol == ApiProtocol.openaiResponses ||
        protocol == ApiProtocol.openaiCompletions) {
      return const {
        PromptCacheRouting.auto: '自动（已知端点）',
        PromptCacheRouting.bodyKey: '会话键 · prompt_cache_key',
        PromptCacheRouting.sessionHeader: '会话头 · x-session-id',
        PromptCacheRouting.opencodeSessionHeader: '会话头 · x-opencode-session',
        PromptCacheRouting.omit: '不自动添加',
      };
    }
    return const {
      PromptCacheRouting.auto: '自动（已知端点）',
      PromptCacheRouting.opencodeSessionHeader: '会话头 · x-opencode-session',
      PromptCacheRouting.sessionHeader: '会话头 · x-session-id',
      PromptCacheRouting.omit: '不自动添加',
    };
  }

  @override
  Widget build(BuildContext context) {
    final cacheRoutingOptions = _cacheRoutingOptions();
    final cacheRoutingValue =
        cacheRoutingOptions.containsKey(gatewayConfig.promptCacheRouting)
        ? gatewayConfig.promptCacheRouting
        : PromptCacheRouting.auto;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '高级连接'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            if (requiresApiKey)
              QiaoyueSettingsRow(
                key: const ValueKey('provider-api-keys-row'),
                icon: QiaoyueIcons.key,
                title: '多 API Key',
                subtitle: _apiKeysSubtitle(),
                onTap: enabled ? onEditApiKeys : null,
              ),
            QiaoyueSettingsRow(
              key: const ValueKey('provider-proxy-row'),
              icon: QiaoyueIcons.proxy,
              title: '代理',
              subtitle: gatewayConfig.proxy.summaryLabel(),
              onTap: enabled ? onEditProxy : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('provider-headers-row'),
              icon: QiaoyueIcons.fileKey,
              title: '自定义请求头',
              subtitle: _headersSubtitle(),
              onTap: enabled ? onEditHeaders : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('provider-timeout-row'),
              icon: QiaoyueIcons.timedOut,
              title: '请求超时',
              subtitle: gatewayConfig.timeouts.summaryLabel(),
              onTap: enabled ? onEditTimeout : null,
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const QiaoyueFieldLabel('提示缓存路由'),
                  AppDropdown<PromptCacheRouting>(
                    key: const ValueKey('provider-cache-routing-dropdown'),
                    label: '提示缓存路由',
                    value: cacheRoutingValue,
                    options: cacheRoutingOptions,
                    onChanged: enabled ? onPromptCacheRoutingChanged : null,
                  ),
                ],
              ),
            ),
            if (protocol == ApiProtocol.anthropicMessages)
              Padding(
                key: const ValueKey('provider-anthropic-cache-row'),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const QiaoyueFieldLabel('Prompt 缓存（Anthropic）'),
                    AppDropdown<AnthropicCacheRetention>(
                      key: const ValueKey('provider-anthropic-cache-dropdown'),
                      label: 'Prompt 缓存',
                      value: gatewayConfig.anthropicCacheRetention,
                      options: {
                        for (final item in AnthropicCacheRetention.values)
                          item: anthropicCacheRetentionLabel(item),
                      },
                      onChanged: enabled ? onAnthropicCacheChanged : null,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}
