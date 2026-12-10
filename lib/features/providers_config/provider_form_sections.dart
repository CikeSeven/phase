import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dropdown.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/api_protocol.dart';
import '../../../providers/presets/provider_preset.dart';
import 'provider_logo.dart';
import 'provider_ui.dart';
import '../../core/widgets/icons/icons.dart';

String? validateProviderName(String? value) =>
    value == null || value.trim().isEmpty ? '填写服务商名称' : null;

String? validateProviderBaseUrl(String? value) {
  final url = value?.trim() ?? '';
  if (url.isEmpty) return '填写基础地址';
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty) {
    return '填写完整的 http 或 https 地址';
  }
  return null;
}

/// 服务商身份、连接与凭证表单分区（巧月标签在输入框上方规范）。
class ProviderFormSections extends StatelessWidget {
  const ProviderFormSections({
    required this.preset,
    required this.protocol,
    required this.nameController,
    required this.baseUrlController,
    required this.apiKeyController,
    required this.baseUrlFieldKey,
    required this.apiKeyVisible,
    required this.hasSavedKey,
    required this.hasCompatOverrides,
    required this.enabled,
    required this.testing,
    required this.onChoosePreset,
    required this.onProtocolChanged,
    required this.onConnectionChanged,
    required this.onToggleKeyVisibility,
    required this.onTest,
    super.key,
    this.testedModelCount,
    this.testError,
  });

  final ProviderPreset preset;
  final ApiProtocol protocol;
  final TextEditingController nameController;
  final TextEditingController baseUrlController;
  final TextEditingController apiKeyController;
  final GlobalKey<FormFieldState<String>> baseUrlFieldKey;
  final bool apiKeyVisible;
  final bool hasSavedKey;
  final bool hasCompatOverrides;
  final bool enabled;
  final bool testing;
  final int? testedModelCount;
  final String? testError;
  final VoidCallback onChoosePreset;
  final ValueChanged<ApiProtocol> onProtocolChanged;
  final VoidCallback onConnectionChanged;
  final VoidCallback onToggleKeyVisibility;
  final VoidCallback onTest;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final helperStyle = TextStyle(
      fontSize: 12,
      height: 18 / 12,
      color: qy.ink2,
    );
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '基本信息'),
        const SizedBox(height: 10),
        const QiaoyueFieldLabel('服务商预设'),
        Material(
          key: const ValueKey('choose-provider-preset'),
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.controlAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onChoosePreset : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    ProviderLogo(presetId: preset.id, size: 30, logoSize: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        preset.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    QiaoyueIcon(
                      QiaoyueIcons.dropdown,
                      size: 16,
                      color: qy.ink2,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        const QiaoyueFieldLabel('名称', requiredField: true),
        TextFormField(
          key: const ValueKey('provider-name'),
          controller: nameController,
          enabled: enabled,
          decoration: const InputDecoration(hintText: '如：DeepSeek'),
          textInputAction: TextInputAction.next,
          onChanged: (_) => onConnectionChanged(),
          validator: validateProviderName,
        ),
        const SizedBox(height: 16),
        const QiaoyueFieldLabel('API 协议'),
        AppDropdown<ApiProtocol>(
          key: const ValueKey('choose-protocol'),
          label: 'API 协议',
          value: protocol,
          options: {
            for (final item in ApiProtocol.values)
              item: ProviderUi.protocolLabel(item),
          },
          onChanged: enabled ? onProtocolChanged : null,
        ),
        const SizedBox(height: 6),
        Text(ProviderUi.protocolHint(protocol), style: helperStyle),
        if (hasCompatOverrides) ...[
          const SizedBox(height: 6),
          const Align(
            alignment: Alignment.centerLeft,
            child: QiaoyueStatusPill(
              label: '保留自定义兼容设置',
              tone: QiaoyuePillTone.neutral,
              showDot: false,
            ),
          ),
        ],
        const SizedBox(height: 16),
        const QiaoyueFieldLabel('基础地址', requiredField: true),
        TextFormField(
          key: baseUrlFieldKey,
          controller: baseUrlController,
          enabled: enabled,
          autocorrect: false,
          autofillHints: const [AutofillHints.url],
          style: monoStyle,
          decoration: const InputDecoration(hintText: 'https://example.com/v1'),
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          onChanged: (_) => onConnectionChanged(),
          validator: validateProviderBaseUrl,
        ),
        const SizedBox(height: 6),
        Text('API 基础地址，不含生成端点', style: helperStyle),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '凭证'),
        const SizedBox(height: 12),
        if (preset.requiresApiKey) ...[
          const QiaoyueFieldLabel('API Key'),
          TextFormField(
            key: const ValueKey('provider-api-key'),
            controller: apiKeyController,
            enabled: enabled,
            obscureText: !apiKeyVisible,
            autocorrect: false,
            enableSuggestions: false,
            style: monoStyle,
            decoration: InputDecoration(
              hintText: hasSavedKey ? '留空保留原密钥' : 'sk-...',
              suffixIcon: IconButton(
                tooltip: apiKeyVisible ? '隐藏密钥' : '显示密钥',
                onPressed: enabled ? onToggleKeyVisibility : null,
                icon: QiaoyueAnimatedIcon.trigger(
                  QiaoyueMotions.blink,
                  trigger: apiKeyVisible,
                  icon: apiKeyVisible
                      ? QiaoyueIcons.hide
                      : QiaoyueIcons.preview,
                  size: 18,
                  color: qy.ink2,
                ),
              ),
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) => onConnectionChanged(),
          ),
        ] else
          Text(
            hasSavedKey ? '无需 API Key · 原有密钥保留' : '无需 API Key',
            style: TextStyle(fontSize: 14, color: qy.ink2),
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('test-provider'),
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: enabled && !testing ? onTest : null,
              icon: testing
                  ? const QiaoyueAnimatedIcon.loop(
                      QiaoyueMotions.testConnection,
                      size: 15,
                      semanticLabel: '正在测试连接',
                    )
                  : const QiaoyueIcon(QiaoyueIcons.testConnection, size: 15),
              label: Text(testing ? '获取中…' : '测试连接'),
            ),
            if (testError == null && testedModelCount != null) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      QiaoyueAnimatedIcon.trigger(
                        QiaoyueMotions.success,
                        trigger: testedModelCount,
                        playOnMount: true,
                        size: 16,
                        color: qy.ready,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '已连接 · 获取到 $testedModelCount 个模型',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: qy.ready),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
        if (testError != null) ...[
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: QiaoyueFieldError(testError!)),
        ],
      ],
    );
  }
}
