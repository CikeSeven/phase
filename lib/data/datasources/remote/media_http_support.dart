import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../../../core/media/media_image_header.dart';
import '../../../providers/provider_headers.dart';
import '../../models/image_generation.dart';
import '../../models/provider_gateway.dart';
import 'proxy_http_adapter.dart';
import 'web_fetch_client.dart';
import 'web_request_scope.dart';

/// 媒体生成请求统一网络辅助：
/// - 复用服务商代理配置（包括产物下载与 3xx 重定向，跨主机自动剥离鉴权头）；
/// - 完整提取并脱敏服务商错误正文，不再吞没 HTTP 4xx/5xx 或异步任务失败细节；
/// - 提供 Google / DashScope / Volcengine 端点规范化与图片/MP4 魔数校验。
const int maxMediaErrorBodyBytes = 16 * 1024;
const int maxMediaRedirects = 5;

Dio createMediaDio({
  String? apiKey,
  bool googleApiKeyHeader = false,
  Map<String, String> customHeaders = const {},
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
  Duration connectTimeout = const Duration(seconds: 20),
  Duration sendTimeout = const Duration(minutes: 2),
  Duration receiveTimeout = const Duration(minutes: 3),
}) {
  final baseHeaders = <String, String>{};
  if (apiKey != null && apiKey.isNotEmpty) {
    if (googleApiKeyHeader) {
      baseHeaders['x-goog-api-key'] = apiKey;
    } else {
      baseHeaders[HttpHeaders.authorizationHeader] = 'Bearer $apiKey';
    }
  }
  return Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        sendTimeout: sendTimeout,
        receiveTimeout: receiveTimeout,
        followRedirects: false,
        validateStatus: (_) => true,
        headers: mergeProviderHeaders(baseHeaders, customHeaders),
      ),
    )
    ..httpClientAdapter = createProxyHttpAdapter(
      proxy: proxy,
      connectionTimeout: connectTimeout,
      firstByteTimeout: receiveTimeout,
      chunkIdleTimeout: receiveTimeout,
    );
}

/// 规范化 Google Generative AI 基础路径：支持官方根域名及自定义代理路径。
Uri resolveGoogleApiBaseUri(Uri baseUri) {
  final segments = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
  final hasVersion = segments.any(
    (s) => s == 'v1' || s == 'v1beta' || s == 'v1alpha',
  );
  final next = hasVersion ? segments : [...segments, 'v1beta'];
  return baseUri.replace(path: '/${next.join('/')}/');
}

/// 规范化阿里云百炼 DashScope 原生异步根路径：
/// 将默认聊天兼容路径 `/compatible-mode/v1` 自动映射至 `/api/v1/`。
Uri resolveDashScopeApiBaseUri(Uri baseUri) {
  final segments = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
  final compatIndex = segments.indexOf('compatible-mode');
  if (compatIndex >= 0) {
    final prefix = segments.take(compatIndex).toList();
    return baseUri.replace(path: '/${[...prefix, 'api', 'v1'].join('/')}/');
  }
  if (segments.isEmpty) {
    return baseUri.replace(path: '/api/v1/');
  }
  final path = baseUri.path.endsWith('/') ? baseUri.path : '${baseUri.path}/';
  return baseUri.replace(path: path);
}

/// 规范化火山方舟根路径（根域名默认补 `/api/v3/`）。
Uri resolveVolcengineApiBaseUri(Uri baseUri) {
  final path = baseUri.path;
  if (path.isEmpty || path == '/') {
    return baseUri.replace(path: '/api/v3/');
  }
  return baseUri.replace(path: path.endsWith('/') ? path : '$path/');
}

/// 读取并解析 JSON 响应；遇到非 2xx 时保留脱敏后的服务商报错正文。
Future<Map<String, dynamic>> readMediaJsonResponse(
  Response<ResponseBody> response,
  WebRequestScope scope, {
  required String actionLabel,
  int maxBytes = 8 * 1024 * 1024,
}) async {
  final status = response.statusCode ?? 0;
  final data = response.data;
  if (status < 200 || status >= 300) {
    final detail = await readMediaErrorDetail(data, scope);
    throw buildMediaHttpFailure(
      status,
      actionLabel: actionLabel,
      providerDetail: detail,
    );
  }
  if (data == null) {
    throw OperationFailure('$actionLabel未返回数据');
  }
  final body = await readWebResponse(data.stream, scope, maxBytes: maxBytes);
  final decoded = jsonDecode(utf8.decode(body.bytes));
  if (decoded is Map<String, dynamic>) return decoded;
  throw OperationFailure('$actionLabel返回的数据结构无效');
}

/// 安全读取错误响应流中的简明原因并脱敏。
Future<String?> readMediaErrorDetail(
  ResponseBody? body,
  WebRequestScope scope,
) async {
  if (body == null) return null;
  try {
    final read = await readWebResponse(
      body.stream,
      scope,
      maxBytes: maxMediaErrorBodyBytes,
      allowTruncation: true,
    );
    return extractErrorMessageFromBytes(read.bytes);
  } on Object {
    try {
      await body.stream.listen(null).cancel();
    } on Object {
      // 忽略取消时的流关闭异常。
    }
    return null;
  }
}

/// 从错误 JSON 或纯文本正文提取简短可读的服务商原因，并进行敏感信息脱敏。
String? extractErrorMessageFromBytes(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final raw = utf8.decode(bytes, allowMalformed: true).trim();
  if (raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    final extracted = extractErrorMessageFromObject(decoded);
    if (extracted != null) return sanitizeProviderErrorText(extracted);
  } on FormatException {
    // 非 JSON 正文按纯文本截断处理。
  }
  // 避免把整页 HTML 网关错页塞进错误条。
  if (raw.startsWith('<!') || raw.startsWith('<html')) return null;
  return sanitizeProviderErrorText(raw);
}

String? extractErrorMessageFromObject(Object? decoded) {
  if (decoded is String) {
    final trimmed = decoded.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  if (decoded is! Map) return null;
  for (final key in const ['error', 'output', 'data']) {
    final nested = decoded[key];
    if (nested is Map) {
      final msg = extractErrorMessageFromObject(nested);
      if (msg != null) return msg;
    } else if (nested is String && nested.trim().isNotEmpty) {
      return nested.trim();
    }
  }
  for (final key in const ['message', 'detail', 'msg', 'reason', 'error_msg']) {
    final val = decoded[key];
    if (val is String && val.trim().isNotEmpty) return val.trim();
  }
  final code = decoded['code'];
  if (code is String && code.trim().isNotEmpty) return code.trim();
  return null;
}

String sanitizeProviderErrorText(String input) {
  var text = input.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
  // 脱敏 URL 查询参数中的 key/token/sig 等参数
  text = text.replaceAllMapped(
    RegExp(r'(https?://[^\s?]+)\?[^\s"\x27)]+'),
    (m) => m.group(1)!,
  );
  text = text.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._\-]{8,}', caseSensitive: false),
    'Bearer ***',
  );
  text = text.replaceAll(RegExp(r'\bsk-[A-Za-z0-9_\-]{12,}'), 'sk-***');
  if (text.length > 360) {
    text = '${text.substring(0, 360)}…';
  }
  return text;
}

Failure buildMediaHttpFailure(
  int status, {
  required String actionLabel,
  String? providerDetail,
  String? taskId,
}) {
  final suffix = providerDetail != null && providerDetail.isNotEmpty
      ? '：$providerDetail'
      : '';
  return switch (status) {
    401 || 403 => AuthFailure('$actionLabel鉴权失败（HTTP $status）$suffix'),
    402 => MediaApiFailure(
      '$actionLabel余额不足或未启用计费$suffix',
      statusCode: status,
      providerMessage: providerDetail,
      taskId: taskId,
    ),
    404 => MediaApiFailure(
      '找不到$actionLabel接口、模型或任务（HTTP 404）$suffix',
      statusCode: status,
      providerMessage: providerDetail,
      taskId: taskId,
    ),
    429 => RateLimitFailure('$actionLabel触发限流（HTTP 429）$suffix'),
    >= 500 => ServerFailure('$actionLabel服务暂不可用（HTTP $status）$suffix'),
    _ => MediaApiFailure(
      '$actionLabel请求失败（HTTP $status）$suffix',
      statusCode: status,
      providerMessage: providerDetail,
      taskId: taskId,
    ),
  };
}

/// 经同一代理通道下载远程图片字节（支持 3xx 重定向，跨主机自动剥离鉴权头）。
Future<Uint8List> downloadMediaBytes({
  required String url,
  required WebRequestScope scope,
  required ResolvedProxyConfig proxy,
  required int maxBytes,
  Uri? authOrigin,
  Map<String, String> authHeaders = const {},
  String accept = 'image/png, image/jpeg, image/webp, */*;q=0.5',
}) async {
  var current = WebFetchClient.validateUrl(url);
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 3),
      followRedirects: false,
      validateStatus: (_) => true,
    ),
  )..httpClientAdapter = createProxyHttpAdapter(proxy: proxy);
  try {
    for (var hop = 0; hop <= maxMediaRedirects; hop++) {
      scope.check();
      final sameOrigin = _isSameOrigin(authOrigin, current);
      final response = await scope.guard(
        dio.getUri<ResponseBody>(
          current,
          cancelToken: scope.cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: {
              HttpHeaders.acceptHeader: accept,
              if (sameOrigin) ...authHeaders,
            },
          ),
        ),
      );
      final status = response.statusCode ?? 0;
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (const {301, 302, 303, 307, 308}.contains(status) &&
          location != null) {
        await response.data?.stream.listen(null).cancel();
        if (hop == maxMediaRedirects) {
          throw const WebFailure('redirectLimit', '资源下载重定向次数超过上限');
        }
        current = WebFetchClient.validateUrl(
          current.resolve(location).toString(),
        );
        continue;
      }
      if (status < 200 || status >= 300 || response.data == null) {
        final detail = await readMediaErrorDetail(response.data, scope);
        throw buildMediaHttpFailure(
          status,
          actionLabel: '图片下载',
          providerDetail: detail,
        );
      }
      final body = await readWebResponse(
        response.data!.stream,
        scope,
        maxBytes: maxBytes,
      );
      return body.bytes;
    }
    throw const WebFailure('redirectLimit', '资源下载重定向次数超过上限');
  } finally {
    dio.close(force: true);
  }
}

/// 经同一代理通道流式下载视频文件到磁盘（支持 3xx 重定向，跨主机剥离鉴权头）。
Future<void> downloadMediaToFile({
  required String url,
  required File destination,
  required WebRequestScope scope,
  required ResolvedProxyConfig proxy,
  required int maxBytes,
  Uri? authOrigin,
  Map<String, String> authHeaders = const {},
  String accept = 'video/mp4, video/*;q=0.8, */*;q=0.5',
}) async {
  var current = WebFetchClient.validateUrl(url);
  final dio =
      Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 20),
            receiveTimeout: const Duration(minutes: 5),
            followRedirects: false,
            validateStatus: (_) => true,
          ),
        )
        ..httpClientAdapter = createProxyHttpAdapter(
          proxy: proxy,
          firstByteTimeout: const Duration(minutes: 2),
          chunkIdleTimeout: const Duration(minutes: 2),
        );
  try {
    for (var hop = 0; hop <= maxMediaRedirects; hop++) {
      scope.check();
      final sameOrigin = _isSameOrigin(authOrigin, current);
      final response = await scope.guard(
        dio.getUri<ResponseBody>(
          current,
          cancelToken: scope.cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: {
              HttpHeaders.acceptHeader: accept,
              if (sameOrigin) ...authHeaders,
            },
          ),
        ),
      );
      final status = response.statusCode ?? 0;
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (const {301, 302, 303, 307, 308}.contains(status) &&
          location != null) {
        await response.data?.stream.listen(null).cancel();
        if (hop == maxMediaRedirects) {
          throw const WebFailure('redirectLimit', '视频下载重定向次数超过上限');
        }
        current = WebFetchClient.validateUrl(
          current.resolve(location).toString(),
        );
        continue;
      }
      if (status < 200 || status >= 300 || response.data == null) {
        final detail = await readMediaErrorDetail(response.data, scope);
        throw buildMediaHttpFailure(
          status,
          actionLabel: '视频下载',
          providerDetail: detail,
        );
      }
      final declared =
          int.tryParse(
            response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
          ) ??
          0;
      if (declared > maxBytes) {
        await response.data!.stream.listen(null).cancel();
        throw const WebFailure('responseTooLarge', '视频大小超过 256 MiB 上限');
      }
      await writeWebResponse(
        response.data!.stream,
        scope,
        destination,
        maxBytes: maxBytes,
      );
      return;
    }
    throw const WebFailure('redirectLimit', '视频下载重定向次数超过上限');
  } finally {
    dio.close(force: true);
  }
}

bool _isSameOrigin(Uri? origin, Uri target) {
  if (origin == null) return false;
  return origin.scheme == target.scheme &&
      origin.host.toLowerCase() == target.host.toLowerCase() &&
      origin.port == target.port;
}

/// 识别并校验生成图片字节，自动补齐真实宽高与扩展名。
GeneratedImage identifyGeneratedImage(
  Uint8List bytes, {
  required int maxBytes,
}) {
  if (bytes.length > maxBytes) {
    throw const OperationFailure('生成的图像超过 24 MiB 大小上限');
  }
  final header = probeImageHeader(bytes);
  if (header == null ||
      !const {
        'image/png',
        'image/jpeg',
        'image/webp',
      }.contains(header.mimeType)) {
    throw const OperationFailure('生图接口须返回 PNG、JPEG 或 WebP 图片');
  }
  return (
    bytes: bytes,
    mimeType: header.mimeType,
    extension: header.extension,
    width: header.width,
    height: header.height,
  );
}

/// 解析 base64 字符串或 `data:image/...;base64,...` 为原始图片字节。
Uint8List decodeBase64ImagePayload(String encoded, {required int maxBytes}) {
  var payload = encoded.trim();
  if (payload.startsWith('data:')) {
    final comma = payload.indexOf(',');
    if (comma < 0) throw const FormatException('Invalid data URL');
    payload = payload.substring(comma + 1).trim();
  }
  if (payload.isEmpty) throw const FormatException('Empty base64 payload');
  if (payload.length > ((maxBytes + 2) ~/ 3) * 4 + 64) {
    throw const OperationFailure('生成的图像超过 24 MiB 大小上限');
  }
  return base64Decode(payload);
}

/// 校验下载落盘的文件为有效 MP4 / MOV（包含 `ftyp` 盒）或 WebM（EBML 头）。
Future<void> verifyVideoFileHeader(File file) async {
  final input = await file.open();
  try {
    final header = await input.read(12);
    final isMp4 =
        header.length >= 12 &&
        String.fromCharCodes(header.sublist(4, 8)) == 'ftyp';
    final isWebm =
        header.length >= 4 &&
        header[0] == 0x1a &&
        header[1] == 0x45 &&
        header[2] == 0xdf &&
        header[3] == 0xa3;
    if (!isMp4 && !isWebm) {
      throw const OperationFailure('视频服务未返回有效的 MP4/WebM 视频文件');
    }
  } finally {
    await input.close();
  }
}
