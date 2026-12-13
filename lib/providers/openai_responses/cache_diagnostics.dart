import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/utils/logger.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/openai_cache.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/token_usage.dart';

/// 单次运行的调试基线。只持有加盐摘要和同源比较 ID，不保存请求/响应正文。
/// 完成请求才推进基线。取消、失败、预览和其他并发运行不能覆盖它。
class CacheDiagnostics {
  static const enabled = bool.fromEnvironment('PHASE_CACHE_DIAGNOSTICS');

  final _mac = Hmac(sha256, _nonce());
  _Sample? _last;
  _Sample? _pending;
  String? _responseId;

  static List<int> _nonce() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(256));
  }

  String _digest(Object? value) =>
      _mac.convert(utf8.encode(jsonEncode(value))).toString();

  void clear() {
    _last = null;
    _pending = null;
    _responseId = null;
  }

  ChatRequest prepare(
    ProviderProfile profile,
    ChatRequest request,
    String? slot,
  ) {
    final body = request.preparedPayload;
    final input = body?['input'];
    if (profile.protocol != ApiProtocol.openaiResponses ||
        body == null ||
        input is! List) {
      clear();
      return request;
    }
    final owner = _digest([
      profile.id,
      profile.baseUrl,
      request.modelId,
      slot,
      request.cacheScope,
    ]);
    if (_last?.owner != owner) clear();
    final sample = _Sample(
      owner,
      _digest(body['tools']),
      _digest({
        for (final entry in body.entries)
          if (entry.key != 'input' && entry.key != 'tools')
            entry.key: entry.value,
      }),
      input.map(_digest).toList(),
    );
    _pending = sample;
    final previous = _last;
    if (previous == null) return request;
    var shared = 0;
    while (shared < previous.items.length &&
        shared < sample.items.length &&
        previous.items[shared] == sample.items[shared]) {
      shared++;
    }
    AppLogger.debug(
      '缓存比较：共同输入项 $shared/${previous.items.length}，工具变化 ${previous.tools != sample.tools}，参数变化 ${previous.settings != sample.settings}',
    );
    final id = _responseId;
    final options = body['prompt_cache_options'];
    if (id == null ||
        !supportsComparison(profile.baseUrl, request.modelId) ||
        (options != null && options is! Map) ||
        (options is Map && options.containsKey('comparison_response_id'))) {
      return request;
    }
    return request.copyWith(
      preparedPayload: {
        ...body,
        'prompt_cache_options': {
          if (options is Map) ...options.cast<String, dynamic>(),
          'comparison_response_id': id,
        },
      },
    );
  }

  void finish(ResponseEnd end, {TokenUsage? usage}) {
    final next = _pending;
    _pending = null;
    if (!end.complete || !end.hasVisibleContent || next == null) return;
    _last = next;
    final data = end.cacheComparison;
    final id = data?['id'];
    _responseId =
        id is String && RegExp(r'^resp_[A-Za-z0-9_-]{1,128}$').hasMatch(id)
        ? id
        : null;
    // 自定义网关可返回任意字符串。日志严格使用本地枚举和整数。
    final type = data?['type'];
    final reason = type == 'cache_miss' ? (data?['reason']) : type;
    final category = _reasons.contains(reason) ? reason : 'unknown';
    final removed = data?['removed'];
    String count(UsageField field) => usage?.value(field)?.toString() ?? '未知';
    AppLogger.debug(
      '缓存诊断：$category，前缀变更移除推理项 ${removed is int ? removed : 0}，'
      '输入 ${count(UsageField.promptTokens)}，读取 ${count(UsageField.cacheReadTokens)}，写入 ${count(UsageField.cacheWriteTokens)}',
    );
  }

  static bool supportsComparison(String baseUrl, String model) {
    final uri = Uri.tryParse(baseUrl);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'api.openai.com' &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        (uri.path == '/v1' || uri.path == '/v1/') &&
        openAiCacheWriteModels.contains(model);
  }

  static const _reasons = {
    'cache_hit',
    'comparison_response_not_found',
    'unavailable',
    'input_changed',
    'tools_changed',
    'model_changed',
    'service_tier_changed',
    'prompt_cache_key_changed',
    'context_compacted',
    'reasoning_effort_changed',
    'verbosity_changed',
    'text_format_changed',
  };
}

class _Sample {
  const _Sample(this.owner, this.tools, this.settings, this.items);
  final String owner;
  final String tools;
  final String settings;
  final List<String> items;
}
