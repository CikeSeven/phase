import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/features/content/local_web_preview_server.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_web_preview_srv_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<({HttpClientResponse response, String body})> fetch(
    HttpClient client,
    Uri uri, {
    String method = 'GET',
    List<Cookie> cookies = const [],
    Map<String, String> headers = const {},
    bool followRedirects = false,
  }) async {
    final request = await client.openUrl(method, uri);
    request.followRedirects = followRedirects;
    if (cookies.isNotEmpty) {
      request.cookies.addAll(cookies);
    }
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    return (response: response, body: body);
  }

  test('鉴权跳转后可同源读取入口 HTML、相对 CSS/JS/子目录 index 与字节范围', () async {
    final workspace = Directory(p.join(tempDir.path, 'site'))..createSync();
    final entry = File(p.join(workspace.path, 'index.html'))
      ..writeAsStringSync('<!doctype html><h1>你好世界</h1>');
    File(p.join(workspace.path, 'style.css'))
        .writeAsStringSync('body { color: #1F2328; }');
    File(p.join(workspace.path, 'app.mjs'))
        .writeAsStringSync('export const v = 42;');
    final docsDir = Directory(p.join(workspace.path, 'docs'))..createSync();
    File(p.join(docsDir.path, 'index.html'))
        .writeAsStringSync('<p>docs page</p>');

    final server = await LocalWebPreviewServer.start(
      entryFile: entry,
      baseDirectory: workspace.path,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
    });

    expect(server.isSameOrigin(server.entryUri), isTrue);
    expect(server.isSameOrigin(Uri.parse('https://example.com')), isFalse);

    // 1. 无 Cookie 直接访问被拒绝。
    final unauth = await fetch(client, server.entryUri);
    expect(unauth.response.statusCode, HttpStatus.forbidden);

    // 2. 通过 initialUri 鉴权获得端口隔离 Cookie 并 302 跳转至入口路径。
    final auth = await fetch(client, server.initialUri);
    expect(auth.response.statusCode, HttpStatus.found);
    expect(
      auth.response.headers.value(HttpHeaders.locationHeader),
      '/index.html',
    );
    final cookies = auth.response.cookies;
    expect(cookies, hasLength(1));
    expect(cookies.single.name, '__phase_preview_${server.port}');
    expect(cookies.single.httpOnly, isTrue);

    // 3. 携带 Cookie 正常读取 HTML、CSS、ES Module 与子目录默认页。
    final htmlRes = await fetch(client, server.entryUri, cookies: cookies);
    expect(htmlRes.response.statusCode, HttpStatus.ok);
    expect(
      htmlRes.response.headers.value(HttpHeaders.contentTypeHeader),
      'text/html; charset=utf-8',
    );
    expect(htmlRes.response.headers.value('x-content-type-options'), 'nosniff');
    expect(htmlRes.body, contains('你好世界'));

    final cssRes = await fetch(
      client,
      server.entryUri.resolve('/style.css'),
      cookies: cookies,
    );
    expect(cssRes.response.statusCode, HttpStatus.ok);
    expect(
      cssRes.response.headers.value(HttpHeaders.contentTypeHeader),
      'text/css; charset=utf-8',
    );

    final jsRes = await fetch(
      client,
      server.entryUri.resolve('/app.mjs'),
      cookies: cookies,
    );
    expect(jsRes.response.statusCode, HttpStatus.ok);
    expect(
      jsRes.response.headers.value(HttpHeaders.contentTypeHeader),
      'application/javascript; charset=utf-8',
    );

    final docsRes = await fetch(
      client,
      server.entryUri.resolve('/docs/'),
      cookies: cookies,
    );
    expect(docsRes.response.statusCode, HttpStatus.ok);
    expect(docsRes.body, '<p>docs page</p>');

    // 4. HEAD 与 Range 请求行为正确。
    final headRes = await fetch(
      client,
      server.entryUri,
      method: 'HEAD',
      cookies: cookies,
    );
    expect(headRes.response.statusCode, HttpStatus.ok);
    expect(headRes.body, isEmpty);

    final rangeRes = await fetch(
      client,
      server.entryUri.resolve('/style.css'),
      cookies: cookies,
      headers: {HttpHeaders.rangeHeader: 'bytes=0-3'},
    );
    expect(rangeRes.response.statusCode, HttpStatus.partialContent);
    expect(rangeRes.body, 'body');

    final badRange = await fetch(
      client,
      server.entryUri.resolve('/style.css'),
      cookies: cookies,
      headers: {HttpHeaders.rangeHeader: 'bytes=9999-10000'},
    );
    expect(
      badRange.response.statusCode,
      HttpStatus.requestedRangeNotSatisfiable,
    );

    // 5. 缺失 favicon 返回 204，非 GET/HEAD 返回 405。
    final favRes = await fetch(
      client,
      server.entryUri.resolve('/favicon.ico'),
      cookies: cookies,
    );
    expect(favRes.response.statusCode, HttpStatus.noContent);

    final postRes = await fetch(
      client,
      server.entryUri,
      method: 'POST',
      cookies: cookies,
    );
    expect(postRes.response.statusCode, HttpStatus.methodNotAllowed);
  });

  test('阻断跨站请求、错误令牌、路径穿越与符号链接越界，并遵守单文件隔离模式', () async {
    final secretFile = File(p.join(tempDir.path, 'secret.txt'))
      ..writeAsStringSync('TOP_SECRET');
    final workspace = Directory(p.join(tempDir.path, 'site'))..createSync();
    final entry = File(p.join(workspace.path, 'index.html'))
      ..writeAsStringSync('<p>ok</p>');
    File(p.join(workspace.path, 'sibling.txt')).writeAsStringSync('sibling');
    Link(p.join(workspace.path, 'escape.txt')).createSync(secretFile.path);

    final server = await LocalWebPreviewServer.start(
      entryFile: entry,
      baseDirectory: workspace.path,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
    });

    // 错误令牌与开放重定向被拒绝。
    final badToken = await fetch(
      client,
      server.initialUri.replace(
        queryParameters: {'t': 'wrong', 'next': '/index.html'},
      ),
    );
    expect(badToken.response.statusCode, HttpStatus.forbidden);

    final openRedirect = await fetch(
      client,
      server.initialUri.replace(
        queryParameters: {
          't': server.initialUri.queryParameters['t']!,
          'next': '//evil.example/steal',
        },
      ),
    );
    expect(openRedirect.response.statusCode, HttpStatus.forbidden);

    final auth = await fetch(client, server.initialUri);
    final cookies = auth.response.cookies;

    // 跨站与异源请求被拒绝。
    final crossSite = await fetch(
      client,
      server.entryUri,
      cookies: cookies,
      headers: {'sec-fetch-site': 'cross-site'},
    );
    expect(crossSite.response.statusCode, HttpStatus.forbidden);

    final foreignOrigin = await fetch(
      client,
      server.entryUri,
      cookies: cookies,
      headers: {'origin': 'https://evil.example'},
    );
    expect(foreignOrigin.response.statusCode, HttpStatus.forbidden);

    // 路径穿越与越界符号链接被阻断。
    final traversal = await fetch(
      client,
      Uri.parse('http://127.0.0.1:${server.port}/%2e%2e/secret.txt'),
      cookies: cookies,
    );
    expect(traversal.response.statusCode, HttpStatus.notFound);

    final symlinkEscape = await fetch(
      client,
      server.entryUri.resolve('/escape.txt'),
      cookies: cookies,
    );
    expect(symlinkEscape.response.statusCode, HttpStatus.notFound);

    // 单文件隔离模式仅暴露入口文件本身，不暴露同级文件。
    final isolated = await LocalWebPreviewServer.start(
      entryFile: entry,
      singleFileOnly: true,
    );
    addTearDown(isolated.close);
    final isoAuth = await fetch(client, isolated.initialUri);
    final isoCookies = isoAuth.response.cookies;

    final isoEntry = await fetch(
      client,
      isolated.entryUri,
      cookies: isoCookies,
    );
    expect(isoEntry.response.statusCode, HttpStatus.ok);

    final isoSibling = await fetch(
      client,
      isolated.entryUri.resolve('/sibling.txt'),
      cookies: isoCookies,
    );
    expect(isoSibling.response.statusCode, HttpStatus.notFound);
  });
}
