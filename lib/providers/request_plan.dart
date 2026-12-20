import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/media/media_input_spec.dart';
import '../core/utils/token_estimator.dart';
import '../data/models/api_protocol.dart';
import '../data/models/chat_request.dart';
import '../data/models/model_catalog.dart';
import '../data/models/openai_compat.dart';
import '../data/models/provider_profile.dart';
import '../data/models/tool_source.dart';
import 'attachment_encoder.dart';
import 'anthropic_messages/anthropic_decoder.dart';
import 'google_generative_ai/google_decoder.dart';
import 'openai_completions/openai_completions_provider.dart';
import 'openai_responses/responses_decoder.dart';

/// Bounded LRU cache for image payload fingerprints so multi-MB base64 images are
/// SHA-256 hashed at most once across repeated context measurements & turns.
final LinkedHashMap<Object, String> _imageFingerprintCache =
    LinkedHashMap<Object, String>();
const int _maxImageFingerprintCacheEntries = 128;

String _cachedImageFingerprint(Map<Object?, Object?> imageMap) {
  final dataStr = _extractLargeImageDataString(imageMap);
  if (dataStr != null && dataStr.length > 256) {
    final key = (
      imageMap['type'],
      dataStr.length,
      dataStr.substring(0, 64),
      dataStr.substring(dataStr.length - 64),
      dataStr.codeUnitAt(dataStr.length >> 1),
    );
    final cached = _imageFingerprintCache.remove(key);
    if (cached != null) {
      _imageFingerprintCache[key] = cached;
      return cached;
    }
    final digest = contextHash(imageMap);
    if (_imageFingerprintCache.length >= _maxImageFingerprintCacheEntries) {
      _imageFingerprintCache.remove(_imageFingerprintCache.keys.first);
    }
    _imageFingerprintCache[key] = digest;
    return digest;
  }
  return contextHash(imageMap);
}

String? _extractLargeImageDataString(Map<Object?, Object?> map) {
  final imageUrl = map['image_url'];
  if (imageUrl is Map && imageUrl['url'] is String) {
    return imageUrl['url'] as String;
  }
  if (imageUrl is String) return imageUrl;
  final audioUrl = map['audio_url'];
  if (audioUrl is String) return audioUrl;
  final inputAudio = map['input_audio'];
  if (inputAudio is Map && inputAudio['data'] is String) {
    return inputAudio['data'] as String;
  }
  final videoUrl = map['video_url'];
  if (videoUrl is Map && videoUrl['url'] is String) {
    return videoUrl['url'] as String;
  }
  if (videoUrl is String) return videoUrl;
  final source = map['source'];
  if (source is Map && source['data'] is String) {
    return source['data'] as String;
  }
  final inlineData = map['inline_data'] ?? map['inlineData'];
  if (inlineData is Map && inlineData['data'] is String) {
    return inlineData['data'] as String;
  }
  return null;
}

String? _inlineMediaMimeType(Map<Object?, Object?> map) {
  final inlineData = map['inline_data'] ?? map['inlineData'];
  if (inlineData is Map) {
    final mime = inlineData['mime_type'] ?? inlineData['mimeType'];
    if (mime is String) return mime.toLowerCase();
  }
  return null;
}

bool _isRemoteUrl(String? data) =>
    data != null && (data.startsWith('http://') || data.startsWith('https://'));

int _estimatedDecodedBytes(String? data) {
  if (data == null || data.isEmpty || _isRemoteUrl(data)) return 0;
  final comma = data.startsWith('data:') ? data.indexOf(',') : -1;
  final payloadLen = comma >= 0 ? data.length - comma - 1 : data.length;
  return (payloadLen * 3) ~/ 4;
}

({int width, int height})? _probeBase64ImageDimensions(String? data) {
  if (data == null || data.isEmpty || _isRemoteUrl(data)) return null;
  final comma = data.startsWith('data:') ? data.indexOf(',') : -1;
  final start = comma >= 0 ? comma + 1 : 0;
  if (start >= data.length) return null;
  final remaining = data.length - start;
  // 仅解码头部至多 12 KiB（16384 base64 字符），足以覆盖 PNG/GIF/WebP 魔数与绝大多数 JPEG SOF 段。
  final take = remaining > 16384 ? 16384 : remaining;
  final aligned = take - (take % 4);
  if (aligned < 16) return null;
  try {
    final prefix = base64Decode(data.substring(start, start + aligned));
    return probeImageDimensions(prefix);
  } on FormatException {
    return null;
  }
}

/// 复用适配器编码器；此负载也是随后真正发送的负载，计量不另写协议规则。
class RequestPlan {
  RequestPlan(
    this.request,
    this.payload,
    this.profile, {
    ModelCatalog? catalog,
  }) {
    final input = <String, dynamic>{};
    for (final key in const [
      'system',
      'systemInstruction',
      'messages',
      'input',
      'contents',
      'tools',
    ]) {
      if (payload.containsKey(key)) input[key] = _project(payload[key]);
    }
    inputFingerprint = contextHash(input);
    final params = Map<String, dynamic>.of(payload)
      ..removeWhere((k, _) => input.containsKey(k));
    // 只移除已知不改变上下文的 OpenAI 缓存控制参数；比较 ID 也不应进入持久化快照。
    if (profile.protocol == ApiProtocol.openaiResponses ||
        profile.protocol == ApiProtocol.openaiCompletions) {
      params
        ..remove('prompt_cache_key')
        ..remove('prompt_cache_retention');
      if (params['prompt_cache_options'] case final Map options) {
        final rest = Map.of(options)
          ..remove('mode')
          ..remove('ttl')
          ..remove('comparison_response_id');
        if (rest.isEmpty) {
          params.remove('prompt_cache_options');
        } else {
          params['prompt_cache_options'] = rest;
        }
      }
    }
    final supportsImages = modelSupportsImages(
      profile,
      request.modelId,
      catalog: catalog,
    );
    final supportsAudio = modelSupportsAudio(
      profile,
      request.modelId,
      catalog: catalog,
    );
    final supportsVideo = modelSupportsVideo(
      profile,
      request.modelId,
      catalog: catalog,
    );
    configurationFingerprint = contextHash({
      'profile': profile.id,
      'protocol': profile.protocol.name,
      'endpoint': profile.baseUrl,
      'images': supportsImages,
      if (supportsAudio) 'audio': true,
      if (supportsVideo) 'video': true,
      'reasoning': modelSupportsReasoning(profile, request.modelId),
      'parameters': params,
      'system': request.systemPrompt,
      'tools': input['tools'],
    });
    final systemItems = <Object?>[];
    final messageItems = <Object?>[];
    for (final key in const ['system', 'systemInstruction']) {
      if (input[key] != null) systemItems.add(input[key]);
    }
    for (final key in const ['messages', 'input', 'contents']) {
      for (final item in input[key] as List? ?? []) {
        if (item is Map &&
            const ['system', 'developer'].contains(item['role'])) {
          systemItems.add(item);
        } else {
          messageItems.add(item);
        }
      }
    }
    systemTokens = TokenEstimator.estimateJson(systemItems);
    toolTokens = input['tools'] == null
        ? 0
        : TokenEstimator.estimateJson(input['tools']);
    messageTokens = TokenEstimator.estimateJson(messageItems) + 16;
    final generation = payload['generationConfig'];
    effectiveOutputTokens = switch (profile.protocol) {
      ApiProtocol.anthropicMessages => payload['max_tokens'] as int?,
      ApiProtocol.openaiResponses => payload['max_output_tokens'] as int?,
      ApiProtocol.openaiCompletions =>
        (payload['max_completion_tokens'] ?? payload['max_tokens']) as int?,
      ApiProtocol.googleGenerativeAi =>
        generation is Map ? generation['maxOutputTokens'] as int? : null,
    };
    configurationSnapshot = freezeJson({
      'protocol': profile.protocol.name,
      'parameters': params,
      'supportsImages': supportsImages,
      if (supportsAudio) 'supportsAudio': true,
      if (supportsVideo) 'supportsVideo': true,
      'supportsReasoning': modelSupportsReasoning(profile, request.modelId),
      'endpointFingerprint': contextHash(profile.baseUrl),
      'systemFingerprint': contextHash(systemItems),
      'toolsFingerprint': contextHash(input['tools']),
    });
  }
  final ChatRequest request;
  final ProviderProfile profile;
  final Map<String, dynamic> payload;
  late final String configurationFingerprint;
  late final Map<String, dynamic> configurationSnapshot;
  late final String inputFingerprint;
  late final int systemTokens;
  late final int toolTokens;
  late final int messageTokens;
  int imageTokens = 0;
  late final int? effectiveOutputTokens;
  int get estimatedInputTokens =>
      systemTokens + toolTokens + messageTokens + imageTokens;
  ChatRequest get prepared => request.copyWith(preparedPayload: payload);

  Object? _project(Object? value) {
    if (value is List) {
      // Fast path: avoid allocating a new list when no child needs image projection.
      List<Object?>? copy;
      for (var i = 0; i < value.length; i++) {
        final item = value[i];
        final projected = _project(item);
        if (copy != null) {
          copy[i] = projected;
        } else if (!identical(projected, item)) {
          copy = List<Object?>.of(value);
          copy[i] = projected;
        }
      }
      return copy ?? value;
    }
    if (value is Map) {
      final inlineMime = _inlineMediaMimeType(value);
      final rawAudioUrl = value['audio_url'];
      final isAudio =
          value['type'] == 'input_audio' ||
          (rawAudioUrl is String && rawAudioUrl.startsWith('data:')) ||
          (inlineMime != null && inlineMime.startsWith('audio/'));
      if (isAudio) {
        final decodedBytes = _estimatedDecodedBytes(
          _extractLargeImageDataString(value),
        );
        imageTokens += estimateAudioTokens(byteLength: decodedBytes);
        return {
          'audioFingerprint': _cachedImageFingerprint(value),
          if (value['start_seconds'] != null)
            'start_seconds': value['start_seconds'],
        };
      }
      final isVideo =
          value['type'] == 'video_url' ||
          (inlineMime != null && inlineMime.startsWith('video/'));
      if (isVideo) {
        final decodedBytes = _estimatedDecodedBytes(
          _extractLargeImageDataString(value),
        );
        imageTokens += estimateVideoTokens(byteLength: decodedBytes);
        return {'videoFingerprint': _cachedImageFingerprint(value)};
      }
      final rawImageUrl = value['image_url'];
      final isImage =
          value['type'] == 'image_url' ||
          value['type'] == 'input_image' ||
          value['type'] == 'image' ||
          (rawImageUrl is String && rawImageUrl.startsWith('data:')) ||
          value.containsKey('inline_data') ||
          value.containsKey('inlineData');
      if (isImage) {
        final dataStr = _extractLargeImageDataString(value);
        final decodedBytes = _estimatedDecodedBytes(dataStr);
        final dims = _probeBase64ImageDimensions(dataStr);
        imageTokens += estimateImageTokens(
          width: dims?.width,
          height: dims?.height,
          byteLength: decodedBytes > 0 ? decodedBytes : null,
        );
        return {
          'imageFingerprint': _cachedImageFingerprint(value),
          if (value['timestamp_seconds'] != null)
            'timestamp_seconds': value['timestamp_seconds'],
        };
      }
      Map<String, Object?>? copy;
      for (final e in value.entries) {
        final v = e.value;
        final projected = _project(v);
        if (copy != null) {
          copy[e.key.toString()] = projected;
        } else if (!identical(projected, v) || e.key is! String) {
          copy = <String, Object?>{};
          for (final prev in value.entries) {
            if (identical(prev.key, e.key)) break;
            copy[prev.key.toString()] = prev.value;
          }
          copy[e.key.toString()] = projected;
        }
      }
      return copy ?? value;
    }
    return value;
  }
}

Future<RequestPlan> planRequest(
  ProviderProfile profile,
  ChatRequest request, {
  ModelCatalog? catalog,
}) async {
  final normalizedRequest = normalizeRequestReasoningEffort(
    profile,
    request,
    catalog: catalog,
  );
  final images = modelSupportsImages(
    profile,
    normalizedRequest.modelId,
    catalog: catalog,
  );
  final audio = modelSupportsAudio(
    profile,
    normalizedRequest.modelId,
    catalog: catalog,
  );
  final video = modelSupportsVideo(
    profile,
    normalizedRequest.modelId,
    catalog: catalog,
  );
  final reasoning = modelSupportsReasoning(profile, normalizedRequest.modelId);
  final payload = await switch (profile.protocol) {
    ApiProtocol.openaiCompletions => buildCompletionsPayload(
      normalizedRequest,
      compat: OpenAiCompat.resolve(profile.baseUrl, profile.compatOverrides),
      supportsImages: images,
      supportsAudio: audio,
      supportsVideo: video,
      supportsReasoning: reasoning,
    ),
    ApiProtocol.openaiResponses => buildResponsesPayload(
      normalizedRequest,
      supportsImages: images,
      supportsAudio: audio,
      supportsVideo: video,
      supportsReasoning: reasoning,
    ),
    ApiProtocol.anthropicMessages => buildAnthropicPayload(
      normalizedRequest,
      supportsImages: images,
      supportsAudio: audio,
      supportsVideo: video,
      supportsReasoning: reasoning,
      cacheRetention: profile.gatewayConfig.anthropicCacheRetention,
    ),
    ApiProtocol.googleGenerativeAi => buildGooglePayload(
      normalizedRequest,
      supportsImages: images,
      supportsAudio: audio,
      supportsVideo: video,
      supportsReasoning: reasoning,
    ),
  };
  return RequestPlan(
    normalizedRequest,
    freezeJson(payload),
    profile,
    catalog: catalog,
  );
}

/// Zero-copy streaming canonical SHA-256 hash: walks the JSON tree in sorted key order
/// directly into a chunked UTF-8 -> SHA-256 sink with ZERO intermediate canonical map
/// clones and ZERO giant concatenated JSON strings (byte-for-byte identical output).
String contextHash(Object? value) {
  final digestSink = _SingleDigestSink();
  final shaSink = sha256.startChunkedConversion(digestSink);
  final utf8Sink = utf8.encoder.startChunkedConversion(shaSink);
  _writeCanonicalJson(value, utf8Sink);
  utf8Sink.close();
  return digestSink.digest.toString();
}

void _writeCanonicalJson(Object? item, StringConversionSink sink) {
  if (item == null) {
    sink.add('null');
    return;
  }
  if (item is bool) {
    sink.add(item ? 'true' : 'false');
    return;
  }
  if (item is num) {
    sink.add(jsonEncode(item));
    return;
  }
  if (item is String) {
    sink.add(jsonEncode(item));
    return;
  }
  if (item is List) {
    sink.add('[');
    for (var i = 0; i < item.length; i++) {
      if (i > 0) sink.add(',');
      _writeCanonicalJson(item[i], sink);
    }
    sink.add(']');
    return;
  }
  if (item is Map) {
    final keys = item.keys.map((k) => k.toString()).toList(growable: false)
      ..sort();
    sink.add('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) sink.add(',');
      final key = keys[i];
      sink.add(jsonEncode(key));
      sink.add(':');
      _writeCanonicalJson(item[key], sink);
    }
    sink.add('}');
    return;
  }
  sink.add(jsonEncode(item));
}

/// Zero-allocation exact UTF-8 byte length of `jsonEncode(value)` (100% identical to
/// `utf8.encode(jsonEncode(value)).length` without allocating giant intermediate strings/buffers).
int jsonUtf8ByteLength(Object? value) {
  if (value == null) return 4; // null
  if (value is bool) return value ? 4 : 5;
  if (value is int) return value.toString().length;
  if (value is double) return jsonEncode(value).length;
  if (value is String) return _jsonStringUtf8Bytes(value);
  if (value is List) {
    var total = 2; // []
    for (var i = 0; i < value.length; i++) {
      if (i > 0) total += 1; // ,
      total += jsonUtf8ByteLength(value[i]);
    }
    return total;
  }
  if (value is Map) {
    var total = 2; // {}
    var first = true;
    for (final entry in value.entries) {
      if (!first) total += 1; // ,
      first = false;
      total += _jsonStringUtf8Bytes(entry.key.toString());
      total += 1; // :
      total += jsonUtf8ByteLength(entry.value);
    }
    return total;
  }
  return utf8.encode(jsonEncode(value)).length;
}

/// Computes exact UTF-8 byte length of `jsonEncode(s)` in a single allocation-free pass.
int _jsonStringUtf8Bytes(String s) {
  var total = 2; // opening + closing quotes
  final len = s.length;
  for (var i = 0; i < len; i++) {
    final cu = s.codeUnitAt(i);
    if (cu < 0x80) {
      if (cu == 0x22 || // "
          cu == 0x5C || // \
          cu == 0x08 || // \b
          cu == 0x0C || // \f
          cu == 0x0A || // \n
          cu == 0x0D || // \r
          cu == 0x09) {
        total += 2;
      } else if (cu < 0x20) {
        total += 6; // \u00XX
      } else {
        total += 1;
      }
    } else if (cu < 0x800) {
      total += 2;
    } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
      final next = s.codeUnitAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        total += 4;
        i++;
      } else {
        total += 3;
      }
    } else {
      total += 3;
    }
  }
  return total;
}

final class _SingleDigestSink implements Sink<Digest> {
  late Digest digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}
