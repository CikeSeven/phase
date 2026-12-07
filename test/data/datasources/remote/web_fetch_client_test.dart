import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/datasources/remote/web_fetch_client.dart';
import 'package:phase/data/datasources/remote/web_request_scope.dart';
import 'package:phase/data/datasources/remote/web_search/web_http_client.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/web_search_result.dart';
import 'package:phase/data/models/web_search_settings.dart';
import 'package:phase/data/repositories/web_search_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/web_search/web_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_secure_storage.dart';

Future<T> _withDirectProxy<T>(Future<T> Function() action) =>
    HttpOverrides.runZoned(
      action,
      findProxyFromEnvironment: (_, _) => 'DIRECT',
    );

void main() {
  const client = WebFetchClient();

  group('WebFetchClient.validateUrl', () {
    test('接受本机、私网和普通 HTTP(S) 地址并去除片段', () {
      expect(
        WebFetchClient.validateUrl('http://127.0.0.1:8080/docs#top').toString(),
        'http://127.0.0.1:8080/docs',
      );
      expect(
        WebFetchClient.validateUrl('http://192.168.1.2/status').toString(),
        'http://192.168.1.2/status',
      );
      expect(
        WebFetchClient.validateUrl('https://198.18.0.1/page#sec').toString(),
        'https://198.18.0.1/page',
      );
    });

    test('拒绝非 HTTP(S) 协议、内嵌凭据、空主机与超长地址', () {
      for (final bad in [
        'file:///etc/hosts',
        'ftp://127.0.0.1/file.txt',
        'http://user:pass@127.0.0.1:8080/secret',
        'https:///missing-host',
        'https://example.com/${'a' * 4090}',
      ]) {
        expect(
          () => WebFetchClient.validateUrl(bad),
          throwsA(
            isA<WebFailure>().having((e) => e.code, 'code', 'invalidUrl'),
          ),
          reason: bad,
        );
      }
    });
  });

  group('WebFetchClient 网络读取', () {
    test('允许读取本机回环地址的 HTML 与 JSON，不再触发公网地址拦截', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path == '/html') {
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            '<html><head><title>本地文档</title></head>'
            '<body><script>bad()</script><main><h1>标题</h1>'
            '<p>正文内容</p><div hidden>隐藏</div></main></body></html>',
          );
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"ok":true}');
        }
        await request.response.close();
      });

      final scope = WebRequestScope(timeout: const Duration(seconds: 10));
      addTearDown(scope.close);

      await _withDirectProxy(() async {
        final htmlResult = await client.fetch(
          'http://127.0.0.1:${server.port}/html',
          scope,
          maxCharacters: 4000,
        );
        expect(htmlResult.statusCode, 200);
        expect(htmlResult.title, '本地文档');
        expect(htmlResult.content, contains('# 标题'));
        expect(htmlResult.content, contains('正文内容'));
        expect(htmlResult.content, isNot(contains('bad()')));
        expect(htmlResult.content, isNot(contains('隐藏')));

        final jsonResult = await client.fetch(
          'http://127.0.0.1:${server.port}/api',
          scope,
          maxCharacters: 4000,
        );
        expect(jsonResult.statusCode, 200);
        expect(jsonResult.content, '{"ok":true}');
      });
    });

    test('保留系统/环境代理查询，不再强制绕过代理', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.text;
        request.response.write('proxied-check');
        await request.response.close();
      });

      final queriedUris = <Uri>[];
      final scope = WebRequestScope(timeout: const Duration(seconds: 10));
      addTearDown(scope.close);

      final result = await HttpOverrides.runZoned(
        () => client.fetch(
          'http://127.0.0.1:${server.port}/check',
          scope,
          maxCharacters: 1000,
        ),
        findProxyFromEnvironment: (uri, _) {
          queriedUris.add(uri);
          return 'DIRECT';
        },
      );

      expect(result.content, 'proxied-check');
      expect(queriedUris, hasLength(1));
      expect(queriedUris.single.path, '/check');
    });

    test('跟随重定向上限内跳转并隔离 Cookie，超限或非法跳转明确失败', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? seenCookieOnTarget;
      server.listen((request) async {
        switch (request.uri.path) {
          case '/start':
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(HttpHeaders.setCookieHeader, 'sid=1');
            request.response.headers.set(HttpHeaders.locationHeader, '/final');
          case '/final':
            seenCookieOnTarget = request.headers.value(
              HttpHeaders.cookieHeader,
            );
            request.response.headers.contentType = ContentType.text;
            request.response.write('arrived');
          case '/loop':
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(HttpHeaders.locationHeader, '/loop');
          case '/bad-redirect':
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(
              HttpHeaders.locationHeader,
              'http://user:pass@127.0.0.1:${server.port}/final',
            );
        }
        await request.response.close();
      });

      final scope = WebRequestScope(timeout: const Duration(seconds: 10));
      addTearDown(scope.close);

      await _withDirectProxy(() async {
        final ok = await client.fetch(
          'http://127.0.0.1:${server.port}/start',
          scope,
          maxCharacters: 1000,
        );
        expect(ok.url, 'http://127.0.0.1:${server.port}/final');
        expect(ok.content, 'arrived');
        expect(seenCookieOnTarget, isNull);

        await expectLater(
          client.fetch(
            'http://127.0.0.1:${server.port}/loop',
            scope,
            maxCharacters: 1000,
          ),
          throwsA(
            isA<WebFailure>().having((e) => e.code, 'code', 'redirectLimit'),
          ),
        );

        await expectLater(
          client.fetch(
            'http://127.0.0.1:${server.port}/bad-redirect',
            scope,
            maxCharacters: 1000,
          ),
          throwsA(
            isA<WebFailure>().having((e) => e.code, 'code', 'invalidUrl'),
          ),
        );
      });
    });

    test('支持回环地址下载图片与视频，并正确映射不支持类型、断连与取消', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final slowStarted = Completer<void>();
      final releaseSlow = Completer<void>();
      addTearDown(() {
        if (!releaseSlow.isCompleted) releaseSlow.complete();
      });
      server.listen((request) async {
        switch (request.uri.path) {
          case '/img':
            request.response.headers.contentType = ContentType('image', 'png');
            request.response.add([0x89, 0x50, 0x4e, 0x47]);
          case '/vid':
            request.response.headers.contentType = ContentType('video', 'mp4');
            request.response.add(utf8.encode('0000ftypmp42'));
          case '/bin':
            request.response.headers.contentType = ContentType.binary;
            request.response.add([1, 2, 3]);
          case '/slow':
            request.response.headers.contentType = ContentType.text;
            request.response.write('partial');
            await request.response.flush();
            if (!slowStarted.isCompleted) slowStarted.complete();
            await releaseSlow.future;
        }
        await request.response.close();
      });

      final tempDir = await Directory.systemTemp.createTemp('web_fetch_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      final scope = WebRequestScope(timeout: const Duration(seconds: 10));
      addTearDown(scope.close);

      await _withDirectProxy(() async {
        final image = await client.fetchImageBytes(
          'http://127.0.0.1:${server.port}/img',
          scope,
          maxBytes: 1024,
        );
        expect(image, [0x89, 0x50, 0x4e, 0x47]);

        final videoFile = File('${tempDir.path}/sample.mp4');
        await client.downloadVideo(
          'http://127.0.0.1:${server.port}/vid',
          scope,
          videoFile,
          maxBytes: 1024,
        );
        expect(await videoFile.readAsString(), '0000ftypmp42');

        await expectLater(
          client.fetch(
            'http://127.0.0.1:${server.port}/bin',
            scope,
            maxCharacters: 1000,
          ),
          throwsA(
            isA<WebFailure>().having(
              (e) => e.code,
              'code',
              'unsupportedContent',
            ),
          ),
        );

        final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final deadPort = closed.port;
        await closed.close(force: true);
        await expectLater(
          client.fetch(
            'http://127.0.0.1:$deadPort/down',
            scope,
            maxCharacters: 1000,
          ),
          throwsA(isA<WebFailure>().having((e) => e.code, 'code', 'network')),
        );

        final cancel = Completer<void>();
        final cancelScope = WebRequestScope(
          timeout: const Duration(seconds: 10),
          cancellation: cancel.future,
        );
        addTearDown(cancelScope.close);
        final pending = client.fetch(
          'http://127.0.0.1:${server.port}/slow',
          cancelScope,
          maxCharacters: 1000,
        );
        await slowStarted.future;
        cancel.complete();
        await expectLater(
          pending,
          throwsA(isA<WebFailure>().having((e) => e.code, 'code', 'cancelled')),
        );
      });
    });
  });

  group('WebFetchTool', () {
    test('工具描述与入参不再限定公网，且可直接读取本地与非 2xx 响应', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final dio = Dio();
      final repository = WebSearchRepository(
        SettingsStorage(prefs),
        SecureKeyStorage(FakeSecureStorage()),
        WebHttpClient(dio),
        const WebFetchClient(),
      );
      addTearDown(() {
        repository.dispose();
        dio.close(force: true);
      });

      final tool = WebFetchTool(repository, const WebSearchSettings());
      expect(tool.description, isNot(contains('公网')));
      final urlProp =
          (tool.inputSchema['properties'] as Map<String, dynamic>)['url']
              as Map<String, dynamic>;
      expect(urlProp['description'], isNot(contains('公网')));
      expect(
        tool.validateArguments({'url': 'http://127.0.0.1:8080/page'}),
        isNull,
      );
      expect(
        tool.validateArguments({'url': 'http://user:pass@127.0.0.1:8080/page'}),
        isNotNull,
      );

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.text;
        if (request.uri.path == '/missing') {
          request.response.statusCode = HttpStatus.notFound;
          request.response.write('not found');
        } else {
          request.response.write('hello local');
        }
        await request.response.close();
      });

      final context = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: _UnusedToolStorage(),
        attachments: const [],
      );

      await _withDirectProxy(() async {
        final ok = await tool.execute(
          {'url': 'http://127.0.0.1:${server.port}/ok'},
          context,
          RunCancellation(),
        );
        expect(ok.ok, isTrue);
        final parsedOk = WebFetchResult.tryParse(ok.content)!;
        expect(parsedOk.statusCode, 200);
        expect(parsedOk.content, 'hello local');

        final notFound = await tool.execute(
          {'url': 'http://127.0.0.1:${server.port}/missing'},
          context,
          RunCancellation(),
        );
        expect(notFound.ok, isFalse);
        expect(notFound.errorCode, 'http404');
        final parsedMissing = WebFetchResult.tryParse(notFound.content)!;
        expect(parsedMissing.statusCode, 404);
        expect(parsedMissing.content, 'not found');
      });
    });
  });
}

class _UnusedToolStorage implements ToolStorage {
  @override
  String artifactsDirectory(String conversationId) => '/tmp';

  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}
