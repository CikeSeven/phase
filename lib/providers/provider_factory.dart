import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/api_protocol.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import 'ai_provider.dart';
export 'ai_provider.dart' show closeAiProvider;
import 'embedding_provider.dart';
export 'embedding_provider.dart' show closeEmbeddingProvider;
import 'anthropic_messages/anthropic_messages_provider.dart';
import 'google_generative_ai/google_generative_ai_provider.dart';
import 'openai_completions/openai_completions_provider.dart';
import 'openai_responses/openai_responses_provider.dart';

part 'provider_factory.g.dart';

/// 由 ProviderProfile + 运行期凭据（API Key、加密自定义请求头、代理）构造对应的 AiProvider 实现。
///
/// 协议差异收敛在各协议实现内，这里只按 profile.protocol 分派。
/// 密钥与加密头由调用方从 SecureKeyStorage 读出后传入，本函数不经手持久化。
AiProvider buildAiProvider(
  ProviderProfile profile,
  String apiKey, {
  Map<String, String> customHeaders = const {},
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
}) {
  return switch (profile.protocol) {
    ApiProtocol.openaiCompletions => OpenAiCompletionsProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
    ApiProtocol.openaiResponses => OpenAiResponsesProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
    ApiProtocol.anthropicMessages => AnthropicMessagesProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
    ApiProtocol.googleGenerativeAi => GoogleGenerativeAiProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
  };
}

/// 通过注入的工厂构造带完整运行期网关凭据的 AiProvider。
///
/// 生产环境使用默认 [buildAiProvider] 时完整透传自定义加密请求头与代理；
/// 测试覆写 `aiProviderFactoryProvider` 时继续走测试桩并传递解析后的 apiKey。
AiProvider buildAiProviderWithCredentials(
  AiProvider Function(ProviderProfile profile, String apiKey) factory,
  ProviderProfile profile,
  ProviderRuntimeCredentials credentials,
) {
  if (identical(factory, buildAiProvider)) {
    return buildAiProvider(
      profile,
      credentials.apiKey,
      customHeaders: credentials.customHeaders,
      proxy: credentials.proxy,
    );
  }
  return factory(profile, credentials.apiKey);
}

/// AiProvider 构造工厂。
///
/// 单独开注入点是为了让测试能 override 成 fake AiProvider，
/// 不必伪造网络层。
@Riverpod(keepAlive: true)
AiProvider Function(ProviderProfile profile, String apiKey) aiProviderFactory(
  Ref ref,
) {
  return buildAiProvider;
}

/// 由 ProviderProfile + 运行期凭据构造对应的 [EmbeddingProvider]。
///
/// OpenAI Completions / Responses 共用 `/embeddings`；Google 使用 `embedContent` /
/// `batchEmbedContents`；Anthropic 明确返回不支持占位，不隐式切协议。
EmbeddingProvider buildEmbeddingProvider(
  ProviderProfile profile,
  String apiKey, {
  Map<String, String> customHeaders = const {},
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
}) {
  return switch (profile.protocol) {
    ApiProtocol.openaiCompletions ||
    ApiProtocol.openaiResponses => OpenAiEmbeddingProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
    ApiProtocol.googleGenerativeAi => GoogleEmbeddingProvider(
      profile: profile,
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
    ),
    ApiProtocol.anthropicMessages => const UnsupportedEmbeddingProvider(
      ApiProtocol.anthropicMessages,
    ),
  };
}

/// 通过注入工厂构造带完整网关凭据的 [EmbeddingProvider]。
EmbeddingProvider buildEmbeddingProviderWithCredentials(
  EmbeddingProvider Function(ProviderProfile profile, String apiKey) factory,
  ProviderProfile profile,
  ProviderRuntimeCredentials credentials,
) {
  if (identical(factory, buildEmbeddingProvider)) {
    return buildEmbeddingProvider(
      profile,
      credentials.apiKey,
      customHeaders: credentials.customHeaders,
      proxy: credentials.proxy,
    );
  }
  return factory(profile, credentials.apiKey);
}

/// EmbeddingProvider 构造工厂（便于单测覆写，不必伪造网络层）。
@Riverpod(keepAlive: true)
EmbeddingProvider Function(ProviderProfile profile, String apiKey)
embeddingProviderFactory(Ref ref) {
  return buildEmbeddingProvider;
}
