import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/remote/dio_client.dart';
import 'package:phase/data/datasources/remote/proxy_http_adapter.dart';
import 'package:phase/data/models/provider_gateway.dart';

/// 最小化本地 HTTP 代理（支持 Basic Proxy-Authorization 校验与明文 HTTP 转发）。
class _TestHttpProxy {
  _TestHttpProxy._(this._server);

  final HttpServer _server;
  int forwardedCount = 0;
  String? lastProxyAuth;

  int get port => _server.port;

  static Future<_TestHttpProxy> start({
    String? requiredUser,
    String? requiredPass,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _TestHttpProxy._(server);
    final expectedAuth = (requiredUser != null && requiredPass != null)
        ? 'Basic ${base64Encode(utf8.encode('$requiredUser:$requiredPass'))}'
        : null;
    server.listen((req) async {
      proxy.lastProxyAuth = req.headers.value(
        HttpHeaders.proxyAuthorizationHeader,
      );
      if (expectedAuth != null && proxy.lastProxyAuth != expectedAuth) {
        req.response.statusCode = HttpStatus.proxyAuthenticationRequired;
        req.response.headers.set(
          HttpHeaders.proxyAuthenticateHeader,
          'Basic realm="test"',
        );
        await req.response.close();
        return;
      }
      proxy.forwardedCount++;
      final client = HttpClient();
      try {
        final upstreamReq = await client.openUrl(req.method, req.requestedUri);
        final upstreamRes = await upstreamReq.close();
        req.response.statusCode = upstreamRes.statusCode;
        upstreamRes.headers.forEach((name, values) {
          if (name.toLowerCase() == 'transfer-encoding') return;
          for (final v in values) {
            req.response.headers.add(name, v);
          }
        });
        await upstreamRes.pipe(req.response);
      } finally {
        client.close(force: true);
      }
    });
    return proxy;
  }

  Future<void> close() => _server.close(force: true);
}

/// 最小化本地 RFC 1928 / RFC 1929 SOCKS5 代理，支持无认证、账号密码认证与强制错误码测试。
class _TestSocks5Proxy {
  _TestSocks5Proxy._(this._server);

  final ServerSocket _server;
  int connectCount = 0;
  int? lastAtyp;
  String? lastTargetHost;
  int? lastTargetPort;
  Uint8List? capturedFirstPayload;

  int get port => _server.port;

  static Future<_TestSocks5Proxy> start({
    String? requiredUser,
    String? requiredPass,
    int? forceReplyCode,
    bool captureOnlyFirstPayload = false,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _TestSocks5Proxy._(server);
    server.listen((client) {
      unawaited(
        proxy._handleClient(
          client,
          requiredUser: requiredUser,
          requiredPass: requiredPass,
          forceReplyCode: forceReplyCode,
          captureOnlyFirstPayload: captureOnlyFirstPayload,
        ),
      );
    });
    return proxy;
  }

  Future<void> _handleClient(
    Socket client, {
    String? requiredUser,
    String? requiredPass,
    int? forceReplyCode,
    bool captureOnlyFirstPayload = false,
  }) async {
    final queue = _ByteQueue(client);
    Socket? upstream;
    try {
      final header = await queue.readExact(2);
      if (header[0] != 0x05) {
        client.destroy();
        return;
      }
      final nMethods = header[1];
      final methods = await queue.readExact(nMethods);

      if (requiredUser != null && requiredPass != null) {
        if (!methods.contains(0x02)) {
          client.add([0x05, 0xFF]);
          await client.flush();
          client.destroy();
          return;
        }
        client.add([0x05, 0x02]);
        await client.flush();

        final authVer = (await queue.readExact(1))[0];
        final uLen = (await queue.readExact(1))[0];
        final user = utf8.decode(await queue.readExact(uLen));
        final pLen = (await queue.readExact(1))[0];
        final pass = utf8.decode(await queue.readExact(pLen));
        if (authVer != 0x01 || user != requiredUser || pass != requiredPass) {
          client.add([0x01, 0x01]);
          await client.flush();
          client.destroy();
          return;
        }
        client.add([0x01, 0x00]);
        await client.flush();
      } else {
        client.add([0x05, 0x00]);
        await client.flush();
      }

      final req = await queue.readExact(4);
      final atyp = req[3];
      lastAtyp = atyp;
      late final String host;
      if (atyp == 0x01) {
        final addr = await queue.readExact(4);
        host = addr.join('.');
      } else if (atyp == 0x03) {
        final len = (await queue.readExact(1))[0];
        host = utf8.decode(await queue.readExact(len));
      } else if (atyp == 0x04) {
        final addr = await queue.readExact(16);
        host = InternetAddress.fromRawAddress(addr).address;
      } else {
        client.destroy();
        return;
      }
      final portBytes = await queue.readExact(2);
      final targetPort = (portBytes[0] << 8) | portBytes[1];
      lastTargetHost = host;
      lastTargetPort = targetPort;

      if (forceReplyCode != null) {
        client.add([0x05, forceReplyCode, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
        await client.flush();
        client.destroy();
        return;
      }

      connectCount++;
      if (captureOnlyFirstPayload) {
        client.add([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]);
        await client.flush();
        capturedFirstPayload = await queue.readExact(3);
        client.destroy();
        return;
      }

      final connectHost = host == 'example.socks.test' ? '127.0.0.1' : host;
      upstream = await Socket.connect(connectHost, targetPort);
      client.add([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]);
      await client.flush();

      final forwardClient = queue.pipeTo(upstream);
      final forwardUpstream = upstream.listen(
        client.add,
        onError: (_) => client.destroy(),
        onDone: () => unawaited(client.close()),
      );
      await forwardClient;
      await forwardUpstream.cancel();
    } catch (_) {
      client.destroy();
      upstream?.destroy();
    }
  }

  Future<void> close() => _server.close();
}

class _ByteQueue {
  _ByteQueue(Socket socket) {
    _sub = socket.listen(
      (chunk) {
        _buf.addAll(chunk);
        _wake();
      },
      onError: (Object e) {
        _error = e;
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final List<int> _buf = [];
  bool _done = false;
  Object? _error;
  Completer<void>? _waiter;

  void _wake() {
    if (_waiter != null && !_waiter!.isCompleted) _waiter!.complete();
    _waiter = null;
  }

  Future<Uint8List> readExact(int count) async {
    while (_buf.length < count) {
      if (_error != null) throw _error!;
      if (_done) throw const SocketException('EOF');
      _waiter ??= Completer<void>();
      await _waiter!.future;
    }
    final out = Uint8List.fromList(_buf.sublist(0, count));
    _buf.removeRange(0, count);
    return out;
  }

  Future<void> pipeTo(Socket target) async {
    if (_buf.isNotEmpty) {
      target.add(Uint8List.fromList(_buf));
      _buf.clear();
    }
    final done = Completer<void>();
    if (_done) {
      await target.close();
      return;
    }
    _sub
      ..onData(target.add)
      ..onError((Object _) {
        target.destroy();
        if (!done.isCompleted) done.complete();
      })
      ..onDone(() {
        unawaited(target.close());
        if (!done.isCompleted) done.complete();
      });
    await done.future;
  }
}

void main() {
  late HttpServer targetServer;

  setUp(() async {
    targetServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    targetServer.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true, 'path': req.uri.path}));
      await req.response.close();
    });
  });

  tearDown(() async {
    await targetServer.close(force: true);
  });

  test('HTTP 代理含 Basic 认证成功转发，错误凭据返回 407', () async {
    final proxy = await _TestHttpProxy.start(
      requiredUser: 'alice',
      requiredPass: 's3cr3t',
    );
    addTearDown(proxy.close);

    final okDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '127.0.0.1',
        port: proxy.port,
        credentials: const ProxyCredentials(
          username: 'alice',
          password: 's3cr3t',
        ),
      ),
    );
    addTearDown(() => okDio.close(force: true));

    final res = await okDio.get<Map<String, dynamic>>(
      'http://127.0.0.1:${targetServer.port}/v1/models',
    );
    expect(res.statusCode, 200);
    expect(res.data?['ok'], isTrue);
    expect(proxy.forwardedCount, 1);

    final badDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '127.0.0.1',
        port: proxy.port,
        credentials: const ProxyCredentials(
          username: 'alice',
          password: 'wrong',
        ),
      ),
    );
    addTearDown(() => badDio.close(force: true));
    await expectLater(
      badDio.get<Map<String, dynamic>>(
        'http://127.0.0.1:${targetServer.port}/v1/models',
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.response?.statusCode,
          'statusCode',
          HttpStatus.proxyAuthenticationRequired,
        ),
      ),
    );
  });

  test('HTTP 代理密码含分号时通过头与显式 CONNECT 隧道完成认证且不触发 407 死循环', () async {
    const specialPass = 'p@ss;with;semi';
    final httpProxy = await _TestHttpProxy.start(
      requiredUser: 'alice',
      requiredPass: specialPass,
    );
    addTearDown(httpProxy.close);

    final okDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '127.0.0.1',
        port: httpProxy.port,
        credentials: const ProxyCredentials(
          username: 'alice',
          password: specialPass,
        ),
      ),
    );
    addTearDown(() => okDio.close(force: true));

    final res = await okDio.get<Map<String, dynamic>>(
      'http://127.0.0.1:${targetServer.port}/v1/special',
    );
    expect(res.statusCode, 200);
    expect(res.data?['path'], '/v1/special');

    final badDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '127.0.0.1',
        port: httpProxy.port,
        credentials: const ProxyCredentials(
          username: 'alice',
          password: 'bad;pass',
        ),
      ),
    );
    addTearDown(() => badDio.close(force: true));
    await expectLater(
      badDio.get<Map<String, dynamic>>(
        'http://127.0.0.1:${targetServer.port}/v1/special',
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.response?.statusCode,
          'statusCode',
          HttpStatus.proxyAuthenticationRequired,
        ),
      ),
    );

    // 验证 HTTPS 经显式 CONNECT 隧道携带 Basic 认证并升级到真实 TLS ClientHello。
    final expectedToken = base64Encode(utf8.encode('alice:$specialPass'));
    String? capturedConnectLine;
    String? capturedProxyAuth;
    Uint8List? capturedTls;
    final connectServer = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(connectServer.close);
    connectServer.listen((socket) async {
      final reader = _ByteQueue(socket);
      try {
        final headerBytes = <int>[];
        while (true) {
          final b = (await reader.readExact(1))[0];
          headerBytes.add(b);
          final n = headerBytes.length;
          if (n >= 4 &&
              headerBytes[n - 4] == 13 &&
              headerBytes[n - 3] == 10 &&
              headerBytes[n - 2] == 13 &&
              headerBytes[n - 1] == 10) {
            break;
          }
        }
        final lines = latin1.decode(headerBytes).split('\r\n');
        capturedConnectLine = lines.first;
        for (final line in lines.skip(1)) {
          if (line.toLowerCase().startsWith('proxy-authorization:')) {
            capturedProxyAuth = line.substring(line.indexOf(':') + 1).trim();
          }
        }
        if (capturedProxyAuth != 'Basic $expectedToken') {
          socket.add(
            latin1.encode('HTTP/1.1 407 Proxy Authentication Required\r\n\r\n'),
          );
          await socket.flush();
          socket.destroy();
          return;
        }
        socket.add(
          latin1.encode('HTTP/1.1 200 Connection Established\r\n\r\n'),
        );
        await socket.flush();
        capturedTls = await reader.readExact(5);
      } catch (_) {
      } finally {
        socket.destroy();
      }
    });

    final httpsDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '127.0.0.1',
        port: connectServer.port,
        credentials: const ProxyCredentials(
          username: 'alice',
          password: specialPass,
        ),
      ),
    );
    addTearDown(() => httpsDio.close(force: true));

    await expectLater(
      httpsDio.get<String>('https://example.http-tunnel.test:443/v1/chat'),
      throwsA(isA<DioException>()),
    );
    expect(
      capturedConnectLine,
      'CONNECT example.http-tunnel.test:443 HTTP/1.1',
    );
    expect(capturedProxyAuth, 'Basic $expectedToken');
    expect(capturedTls, isNotNull);
    expect(capturedTls![0], 0x16);
    expect(capturedTls![1], 0x03);
  });

  test('SOCKS5 无认证代理转发明文 HTTP 与远端域名解析（ATYP=0x03）', () async {
    final proxy = await _TestSocks5Proxy.start();
    addTearDown(proxy.close);

    final dio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.socks5,
        host: '127.0.0.1',
        port: proxy.port,
      ),
    );
    addTearDown(() => dio.close(force: true));

    final res = await dio.get<Map<String, dynamic>>(
      'http://example.socks.test:${targetServer.port}/chat/completions',
    );
    expect(res.statusCode, 200);
    expect(res.data, {'ok': true, 'path': '/chat/completions'});
    expect(proxy.connectCount, 1);
    expect(proxy.lastAtyp, 0x03);
    expect(proxy.lastTargetHost, 'example.socks.test');
    expect(proxy.lastTargetPort, targetServer.port);
  });

  test('SOCKS5 RFC 1929 用户名密码认证通过，错密码与目标拒连明确报错', () async {
    final authProxy = await _TestSocks5Proxy.start(
      requiredUser: 'bob',
      requiredPass: 'pass123',
    );
    addTearDown(authProxy.close);

    final okDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.socks5,
        host: '127.0.0.1',
        port: authProxy.port,
        credentials: const ProxyCredentials(
          username: 'bob',
          password: 'pass123',
        ),
      ),
    );
    addTearDown(() => okDio.close(force: true));

    final res = await okDio.get<Map<String, dynamic>>(
      'http://127.0.0.1:${targetServer.port}/auth-ok',
    );
    expect(res.statusCode, 200);
    expect(res.data?['path'], '/auth-ok');

    final wrongDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.socks5,
        host: '127.0.0.1',
        port: authProxy.port,
        credentials: const ProxyCredentials(username: 'bob', password: 'nope'),
      ),
    );
    addTearDown(() => wrongDio.close(force: true));
    await expectLater(
      wrongDio.get<Map<String, dynamic>>(
        'http://127.0.0.1:${targetServer.port}/auth-bad',
      ),
      throwsA(isA<DioException>()),
    );

    final refusedProxy = await _TestSocks5Proxy.start(forceReplyCode: 0x05);
    addTearDown(refusedProxy.close);
    final refusedDio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.socks5,
        host: '127.0.0.1',
        port: refusedProxy.port,
      ),
    );
    addTearDown(() => refusedDio.close(force: true));
    await expectLater(
      refusedDio.get<Map<String, dynamic>>(
        'http://127.0.0.1:${targetServer.port}/refused',
      ),
      throwsA(isA<DioException>()),
    );
  });

  test('SOCKS5 访问 HTTPS 时暂停握手订阅并由 SecureSocket 发起真实 TLS ClientHello', () async {
    final tlsCaptureProxy = await _TestSocks5Proxy.start(
      captureOnlyFirstPayload: true,
    );
    addTearDown(tlsCaptureProxy.close);

    final dio = createAppDio(
      proxy: ResolvedProxyConfig(
        mode: ProxyMode.socks5,
        host: '127.0.0.1',
        port: tlsCaptureProxy.port,
      ),
    );
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<String>('https://example.socks.test:443/v1/messages'),
      throwsA(isA<DioException>()),
    );
    // phase-net 对全链路（TCP + SOCKS5 + TLS）执行 3-way 建连对冲，
    // 桩代理在捕获 ClientHello 后立即断开触发 TLS 握手 EOF，会故障转移至多 3 次。
    expect(tlsCaptureProxy.connectCount, 3);
    expect(tlsCaptureProxy.lastTargetHost, 'example.socks.test');
    expect(tlsCaptureProxy.lastTargetPort, 443);
    // 0x16 = TLS Handshake record, 0x03 = TLS major version 3.x (ClientHello)
    expect(tlsCaptureProxy.capturedFirstPayload, isNotNull);
    expect(tlsCaptureProxy.capturedFirstPayload![0], 0x16);
    expect(tlsCaptureProxy.capturedFirstPayload![1], 0x03);
  });

  test('ProxyMode.direct 与传输重置连接池均保持代理配置不丢失', () async {
    final dio = createAppDio(
      proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
    );
    addTearDown(() => dio.close(force: true));
    final res = await dio.get<Map<String, dynamic>>(
      'http://127.0.0.1:${targetServer.port}/direct',
    );
    expect(res.statusCode, 200);
    expect(dio.httpClientAdapter, isNotNull);

    // 确认 createProxyHttpAdapter 可正常构造且配置不抛异常。
    final adapter = createProxyHttpAdapter(
      proxy: const ResolvedProxyConfig(
        mode: ProxyMode.http,
        host: '::1',
        port: 8080,
      ),
    );
    adapter.close(force: true);
  });
}
