import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../core/media/media_file_types.dart';

/// 仅限本机回环（`127.0.0.1`）的临时静态文件预览服务。
///
/// 职责边界：
/// - 输入：入口文件 [entryFile]、可选根目录 [baseDirectory] 与是否仅暴露单文件 [singleFileOnly]；
/// - 输出：通过随机端口 + 一次性启动令牌 + 端口隔离 `HttpOnly` Cookie 仅向本应用 WebView 提供静态资源，
///   使本地 HTML 内的相对 CSS / JS / ES Module / 图片 / 字体 / 多页链接可正常加载，
///   同时保持 Android WebView 的 `file://` 与 `content://` 访问关闭；
/// - 副作用：在 `127.0.0.1:0` 绑定临时 TCP 监听端口，调用 [close] 后立即释放。
class LocalWebPreviewServer {
  LocalWebPreviewServer._(
    this._server,
    this._serveRoot,
    this._entryFileCanonical,
    this._entryPath,
    this._singleFileOnly,
    this._authToken,
    this._cookieSecret,
  ) : _cookieName = '__phase_preview_${_server.port}' {
    _subscription = _server.listen(_handleRequest, onError: (_) {});
  }

  static const String _authEndpoint = '/__phase_preview_auth';

  final HttpServer _server;
  final String _serveRoot;
  final String _entryFileCanonical;
  final String _entryPath;
  final bool _singleFileOnly;
  final String _authToken;
  final String _cookieName;
  final String _cookieSecret;
  StreamSubscription<HttpRequest>? _subscription;
  bool _closed = false;

  int get port => _server.port;

  /// 供 WebView 首次加载的鉴权入口地址：校验令牌后种下端口隔离 Cookie 并 302 跳转至真实页面路径。
  Uri get initialUri => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: port,
    path: _authEndpoint,
    queryParameters: <String, String>{'t': _authToken, 'next': _entryPath},
  );

  /// 入口文件的规范同源地址（不含鉴权查询串）。
  Uri get entryUri =>
      Uri(scheme: 'http', host: '127.0.0.1', port: port, path: _entryPath);

  /// 判断目标 URI 是否属于当前预览服务的本机回环同源地址。
  bool isSameOrigin(Uri uri) =>
      uri.scheme == 'http' && uri.host == '127.0.0.1' && uri.port == port;

  static Future<LocalWebPreviewServer> start({
    required File entryFile,
    String? baseDirectory,
    bool singleFileOnly = false,
  }) async {
    final canonicalEntry = await entryFile.resolveSymbolicLinks();
    final parentCanonical = await Directory(p.dirname(canonicalEntry))
        .resolveSymbolicLinks();

    var effectiveSingleFile = singleFileOnly;
    var serveRoot = parentCanonical;

    if (!effectiveSingleFile &&
        baseDirectory != null &&
        baseDirectory.trim().isNotEmpty) {
      final baseDir = Directory(baseDirectory.trim());
      if (await baseDir.exists()) {
        final canonicalBase = await baseDir.resolveSymbolicLinks();
        if (canonicalEntry == canonicalBase ||
            p.isWithin(canonicalBase, canonicalEntry)) {
          serveRoot = canonicalBase;
        }
      }
    } else if (!effectiveSingleFile && _isSharedIsolatedStore(canonicalEntry)) {
      // 应用平坦附件库或系统临时目录里混放了其他会话文件，默认只暴露当前文件本身。
      effectiveSingleFile = true;
    }

    final relative = p.relative(canonicalEntry, from: serveRoot);
    final segments = p
        .split(relative)
        .where((s) => s.isNotEmpty && s != '.')
        .toList(growable: false);
    final entryPath = '/${segments.map(Uri.encodeComponent).join('/')}';

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return LocalWebPreviewServer._(
      server,
      serveRoot,
      canonicalEntry,
      entryPath,
      effectiveSingleFile,
      _randomHex(16),
      _randomHex(16),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    _subscription = null;
    await _server.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    response.headers
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer');

    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }

      final secFetchSite = request.headers.value('sec-fetch-site')?.trim();
      if (secFetchSite == 'cross-site') {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final origin = request.headers.value('origin')?.trim();
      if (origin != null &&
          origin.isNotEmpty &&
          origin != 'null' &&
          origin != 'http://127.0.0.1:$port') {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      if (request.uri.path == _authEndpoint) {
        await _handleAuthBootstrap(request, response);
        return;
      }

      if (!_hasValidCookie(request)) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final target = await _resolveTargetFile(request.uri.path);
      if (target == null) {
        response.statusCode = request.uri.path == '/favicon.ico'
            ? HttpStatus.noContent
            : HttpStatus.notFound;
        await response.close();
        return;
      }

      await _serveFile(request, response, target);
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleAuthBootstrap(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final token = request.uri.queryParameters['t'] ?? '';
    final next = request.uri.queryParameters['next'] ?? _entryPath;
    if (!_constantTimeEquals(token, _authToken) ||
        !next.startsWith('/') ||
        next.startsWith('//') ||
        next.contains('\r') ||
        next.contains('\n')) {
      response.statusCode = HttpStatus.forbidden;
      await response.close();
      return;
    }

    final cookie = Cookie(_cookieName, _cookieSecret)
      ..path = '/'
      ..httpOnly = true
      ..sameSite = SameSite.lax;
    response.cookies.add(cookie);
    response.statusCode = HttpStatus.found;
    response.headers.set(HttpHeaders.locationHeader, next);
    await response.close();
  }

  bool _hasValidCookie(HttpRequest request) {
    for (final cookie in request.cookies) {
      if (cookie.name == _cookieName &&
          _constantTimeEquals(cookie.value, _cookieSecret)) {
        return true;
      }
    }
    return false;
  }

  Future<File?> _resolveTargetFile(String rawPath) async {
    if (rawPath.contains('\u0000') || rawPath.contains(r'\')) return null;

    final rawSegments = rawPath.split('/');
    final decodedSegments = <String>[];
    for (final segment in rawSegments) {
      if (segment.isEmpty) continue;
      final String decoded;
      try {
        decoded = Uri.decodeComponent(segment);
      } on ArgumentError {
        return null;
      }
      if (decoded.isEmpty ||
          decoded == '.' ||
          decoded == '..' ||
          decoded.contains('/') ||
          decoded.contains(r'\') ||
          decoded.contains('\u0000')) {
        return null;
      }
      decodedSegments.add(decoded);
    }

    var candidatePath = decodedSegments.isEmpty
        ? _serveRoot
        : p.normalize(p.joinAll([_serveRoot, ...decodedSegments]));

    if (candidatePath != _serveRoot && !p.isWithin(_serveRoot, candidatePath)) {
      return null;
    }

    if (FileSystemEntity.isDirectorySync(candidatePath)) {
      if (_singleFileOnly) return null;
      final indexFile = File(p.join(candidatePath, 'index.html'));
      if (!await indexFile.exists()) return null;
      candidatePath = indexFile.path;
    }

    final file = File(candidatePath);
    if (!await file.exists()) return null;

    final String canonicalTarget;
    try {
      canonicalTarget = await file.resolveSymbolicLinks();
    } on FileSystemException {
      return null;
    }

    if (canonicalTarget != _serveRoot &&
        !p.isWithin(_serveRoot, canonicalTarget)) {
      return null;
    }
    if (_singleFileOnly && canonicalTarget != _entryFileCanonical) {
      return null;
    }
    return File(canonicalTarget);
  }

  Future<void> _serveFile(
    HttpRequest request,
    HttpResponse response,
    File file,
  ) async {
    final totalLength = await file.length();
    final contentType = _contentTypeForPath(file.path);
    response.headers
      ..set(HttpHeaders.contentTypeHeader, contentType)
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');

    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null &&
        rangeHeader.startsWith('bytes=') &&
        totalLength > 0) {
      final parsed = _parseSingleByteRange(rangeHeader, totalLength);
      if (parsed == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalLength',
        );
        await response.close();
        return;
      }
      final (:start, :end) = parsed;
      final chunkLen = end - start + 1;
      response.statusCode = HttpStatus.partialContent;
      response.headers
        ..set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$totalLength')
        ..set(HttpHeaders.contentLengthHeader, chunkLen);
      if (request.method == 'HEAD') {
        await response.close();
        return;
      }
      await response.addStream(file.openRead(start, end + 1));
      await response.close();
      return;
    }

    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentLengthHeader, totalLength);
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    await response.addStream(file.openRead());
    await response.close();
  }

  static ({int start, int end})? _parseSingleByteRange(
    String header,
    int totalLength,
  ) {
    final spec = header.substring('bytes='.length).trim();
    if (spec.isEmpty || spec.contains(',')) return null;
    final dash = spec.indexOf('-');
    if (dash < 0) return null;
    final startRaw = spec.substring(0, dash).trim();
    final endRaw = spec.substring(dash + 1).trim();

    if (startRaw.isEmpty) {
      final suffix = int.tryParse(endRaw);
      if (suffix == null || suffix <= 0) return null;
      final start = (totalLength - suffix).clamp(0, totalLength - 1);
      return (start: start, end: totalLength - 1);
    }
    final start = int.tryParse(startRaw);
    if (start == null || start < 0 || start >= totalLength) return null;
    if (endRaw.isEmpty) return (start: start, end: totalLength - 1);
    final end = int.tryParse(endRaw);
    if (end == null || end < start) return null;
    return (start: start, end: end >= totalLength ? totalLength - 1 : end);
  }

  static String _contentTypeForPath(String path) {
    final mime = resolveMediaMimeType(null, path);
    if (mime.startsWith('text/') ||
        mime == 'application/javascript' ||
        mime == 'application/json' ||
        mime == 'application/xhtml+xml' ||
        mime == 'application/xml' ||
        mime == 'image/svg+xml') {
      return '$mime; charset=utf-8';
    }
    return mime;
  }

  static bool _isSharedIsolatedStore(String canonicalPath) {
    final normalized = canonicalPath.replaceAll(r'\', '/');
    return normalized.contains('/app_flutter/attachments/') ||
        normalized.contains('/cache/') ||
        normalized.startsWith('/tmp/') ||
        normalized.startsWith('/var/tmp/');
  }

  static String _randomHex(int byteCount) {
    final rng = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < byteCount; i++) {
      buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
