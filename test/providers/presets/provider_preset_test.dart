import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/providers/presets/provider_preset.dart';

void main() {
  test('预设 id 唯一', () {
    final ids = providerPresets.map((p) => p.id).toList();
    expect(ids.toSet(), hasLength(ids.length));
  });

  test('协议均为合法 ApiProtocol，baseUrl 形态正确', () {
    for (final preset in providerPresets) {
      expect(ApiProtocol.values, contains(preset.protocol));
      if (preset.id == 'custom') {
        expect(preset.baseUrl, isEmpty);
      } else {
        expect(preset.baseUrl, startsWith('http'));
      }
    }
  });

  test('关键预设的协议与地址', () {
    expect(presetById('openai').protocol, ApiProtocol.openaiResponses);
    expect(presetById('anthropic').protocol, ApiProtocol.anthropicMessages);
    expect(presetById('google').protocol, ApiProtocol.googleGenerativeAi);
    expect(presetById('deepseek').protocol, ApiProtocol.openaiCompletions);
    expect(presetById('xai').protocol, ApiProtocol.openaiResponses);
    expect(presetById('opencode').protocol, ApiProtocol.openaiCompletions);
    expect(
      presetById('opencode').baseUrl,
      'https://opencode.ai/inference/openai/v1',
    );
    expect(presetById('opencode-go').protocol, ApiProtocol.openaiCompletions);
    expect(
      presetById('opencode-go').baseUrl,
      'https://opencode.ai/inference/go/openai/v1',
    );
  });

  test('OpenCode 预设多协议基础地址解析与官方地址判定', () {
    final opencode = presetById('opencode');
    expect(
      opencode.baseUrlForProtocol(ApiProtocol.openaiCompletions),
      'https://opencode.ai/inference/openai/v1',
    );
    expect(
      opencode.baseUrlForProtocol(ApiProtocol.openaiResponses),
      'https://opencode.ai/inference/openai/v1',
    );
    expect(
      opencode.baseUrlForProtocol(ApiProtocol.anthropicMessages),
      'https://opencode.ai/inference/anthropic',
    );
    expect(
      opencode.baseUrlForProtocol(ApiProtocol.googleGenerativeAi),
      'https://opencode.ai/inference/google',
    );
    expect(
      opencode.isDefaultBaseUrl('https://opencode.ai/inference/anthropic/'),
      isTrue,
    );
    expect(
      opencode.isDefaultBaseUrl('https://proxy.example/inference/openai/v1'),
      isFalse,
    );

    final go = presetById('opencode-go');
    expect(
      go.baseUrlForProtocol(ApiProtocol.anthropicMessages),
      'https://opencode.ai/inference/go/anthropic',
    );
    expect(
      go.baseUrlForProtocol(ApiProtocol.googleGenerativeAi),
      'https://opencode.ai/inference/go/google',
    );
  });

  test('ollama 不需要 API Key', () {
    expect(presetById('ollama').requiresApiKey, isFalse);
    expect(presetById('openai').requiresApiKey, isTrue);
  });

  test('未知 id 回退 custom', () {
    expect(presetById('不存在的').id, 'custom');
  });
}
