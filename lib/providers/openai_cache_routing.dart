import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../core/error/failure.dart';
import '../core/utils/logger.dart';
import '../data/datasources/local/prompt_cache_key.dart';
import '../data/models/api_protocol.dart';
import '../data/models/chat_chunk.dart';
import '../data/models/chat_request.dart';
import '../data/models/openai_cache.dart';
import '../data/models/token_usage.dart';
import '../data/models/provider_gateway.dart';
import '../data/models/provider_profile.dart';

typedef RoutedRequest = ({
  Map<String, dynamic> payload,
  Map<String, String> headers,
});

/// 只在发送聊天请求时增加非计量字段。预览、模型列表和已冻结的
/// preparedPayload 都不能被修改。始终优先使用用户配置的路由信息。
Future<RoutedRequest> routePromptCache(
  ProviderProfile profile,
  ChatRequest request,
  Uri uri,
  Map<String, dynamic> payload,
  Map<String, String> headers, {
  PromptCacheKey? cacheKey,
}) async {
  final original = (payload: payload, headers: headers);
  final scope = request.cacheScope;
  final mode = profile.gatewayConfig.promptCacheRouting;
  if (!uri.hasAuthority ||
      uri.host.isEmpty ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      scope == null ||
      scope.trim().isEmpty ||
      mode == PromptCacheRouting.omit ||
      payload.containsKey('session_id') ||
      payload.containsKey('prompt_cache_key') ||
      headers.keys.any(
        (key) => _sessionHeaders.contains(key.trim().toLowerCase()),
      )) {
    return original;
  }
  final route = mode == PromptCacheRouting.auto
      ? _automatic(uri, request.modelId)
      : mode;
  if (route == PromptCacheRouting.omit) return original;
  if (route == PromptCacheRouting.bodyKey &&
      profile.protocol != ApiProtocol.openaiResponses &&
      profile.protocol != ApiProtocol.openaiCompletions) {
    return original;
  }

  // 本地随机生成的会话/配置 ID 只作为分组输入。不同端点的标识不可直接关联，
  // 不使用 API Key、对话内容或用户的设备信息。
  final input = jsonEncode(['v1', profile.id, uri.origin, uri.path, scope]);
  final prefix = route == PromptCacheRouting.opencodeSessionHeader
      ? 'ses_'
      : 'pc_';
  String key;
  try {
    key = await (cacheKey ?? PromptCacheKey.shared).derive(
      input,
      prefix: prefix,
    );
  } on StorageFailure {
    if (route == PromptCacheRouting.opencodeSessionHeader) {
      // OpenCode Go 强依赖 x-opencode-session 头，安全存储不可用时降级为进程内随机 HMAC 密钥。
      AppLogger.warning('安全存储不可用，OpenCode 会话路由已降级为进程内临时密钥');
      key = _deriveEphemeralOpenCodeSession(input);
    } else {
      AppLogger.warning('安全存储不可用，已略过本次提示缓存路由');
      return original;
    }
  }
  if (route == PromptCacheRouting.opencodeSessionHeader) {
    return (payload: payload, headers: {...headers, 'x-opencode-session': key});
  }
  if (route == PromptCacheRouting.sessionHeader) {
    return (payload: payload, headers: {...headers, 'x-session-id': key});
  }
  return (payload: {...payload, 'prompt_cache_key': key}, headers: headers);
}

Hmac? _ephemeralOpenCodeHmac;

String _deriveEphemeralOpenCodeSession(String input) {
  final mac = _ephemeralOpenCodeHmac ??= Hmac(
    sha256,
    List.generate(32, (_) => Random.secure().nextInt(256)),
  );
  final digest = mac.convert(utf8.encode(input)).toString();
  return 'ses_${digest.substring(0, 48)}';
}

const _sessionHeaders = {
  'x-session-id',
  'session-id',
  'session_id',
  'x-grok-conv-id',
  'x-session-affinity',
  'x-opencode-session',
};

// 官方 5.6 起自动路由。未知别名、第三方中转和非标准路径不做推断。
const _legacyModels = {
  'gpt-4o',
  'gpt-4o-mini',
  'gpt-4.1',
  'gpt-4.1-mini',
  'gpt-4.1-nano',
  'gpt-5',
  'gpt-5-mini',
  'gpt-5-nano',
  'gpt-5.1',
  'gpt-5.2',
  'gpt-5.4',
  'gpt-5.5',
  'gpt-5.5-pro',
  'o3',
  'o4-mini',
};

PromptCacheRouting _automatic(Uri uri, String model) {
  if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty) {
    return PromptCacheRouting.omit;
  }
  if (uri.host == 'opencode.ai') {
    return _isOpenCodeChatPath(uri.path)
        ? PromptCacheRouting.opencodeSessionHeader
        : PromptCacheRouting.omit;
  }
  final base = uri.host == 'openrouter.ai' ? '/api/v1' : '/v1';
  if (uri.path != '$base/responses' && uri.path != '$base/chat/completions') {
    return PromptCacheRouting.omit;
  }
  return switch (uri.host) {
    'api.openai.com' when _legacyModels.contains(model) =>
      PromptCacheRouting.bodyKey,
    'api.x.ai' => PromptCacheRouting.bodyKey,
    'openrouter.ai' => PromptCacheRouting.sessionHeader,
    _ => PromptCacheRouting.omit,
  };
}

bool _isOpenCodeChatPath(String path) {
  if (!path.startsWith('/inference/') && !path.startsWith('/zen/')) {
    return false;
  }
  return path.endsWith('/chat/completions') ||
      path.endsWith('/responses') ||
      path.endsWith('/messages') ||
      (path.contains('/models/') &&
          (path.endsWith(':streamGenerateContent') ||
              path.endsWith(':generateContent')));
}

/// 协议解码器兼容旧模型的 P−R 推导。已知会单独计费写入的模型若漏报 W，
/// 在 Rust 与 Dio 的公共出口丢弃这项推导，避免将写入计为普通输入。
Stream<ChatChunk> normalizeOpenAiUsage(Stream<ChatChunk> stream, String model) {
  var expectsWrites = openAiCacheWriteModels.contains(model);
  return stream.map((chunk) {
    if (chunk is ResponseModel) {
      expectsWrites |= openAiCacheWriteModels.contains(chunk.modelId);
    }
    if (expectsWrites && chunk is UsageChunk) {
      final usage = chunk.usage;
      const field = UsageField.uncachedInputTokens;
      if (usage.cacheWriteTokens == null &&
          usage.source(field) == UsageSource.derived) {
        return UsageChunk(
          usage: TokenUsage(
            promptTokens: usage.promptTokens,
            cacheReadTokens: usage.cacheReadTokens,
            outputTokens: usage.outputTokens,
            reasoningTokens: usage.reasoningTokens,
            totalTokens: usage.totalTokens,
            invalidFields: usage.invalidFields,
            sources: {...usage.sources}..remove(field),
          ),
        );
      }
    }
    return chunk;
  });
}
