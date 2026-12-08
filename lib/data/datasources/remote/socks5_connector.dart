import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../models/provider_gateway.dart';

/// 去除 IPv6 字面量外层方括号，便于传入底层 Socket 与 TLS SNI。
String stripHostBrackets(String host) =>
    host.startsWith('[') && host.endsWith(']')
    ? host.substring(1, host.length - 1)
    : host;

/// 格式化用于 HTTP `Host` / `CONNECT` / `findProxy` 的主机名（IPv6 加方括号）。
String formatAuthorityHost(String host) {
  final bare = stripHostBrackets(host.trim());
  return bare.contains(':') ? '[$bare]' : bare;
}

/// 纯 Dart RFC 1928 / RFC 1929 SOCKS5 连接工厂：
/// - 域名采用 ATYP=0x03 交由远端代理解析，避免本地 DNS 泄漏；
/// - 明文 HTTP 返回 [_HandshakedSocket] 保留握手后可能同包到达的数据；
/// - HTTPS 暂停握手订阅后由 [SecureSocket.secure] 直接接管底层 RawSocket。
Future<ConnectionTask<Socket>> connectViaSocks5(
  Uri uri,
  ResolvedProxyConfig proxy, {
  required Duration timeout,
  SecurityContext? securityContext,
}) async {
  final proxyHost = stripHostBrackets(proxy.host!.trim());
  final proxyPort = proxy.port!;
  final rawTask = await Socket.startConnect(proxyHost, proxyPort);
  var cancelled = false;
  Socket? activeSocket;

  final socketFuture = () async {
    final socket = await rawTask.socket.timeout(timeout);
    activeSocket = socket;
    if (cancelled) {
      socket.destroy();
      throw const SocketException('SOCKS5 代理连接已取消');
    }

    final reader = _BufferedSocketReader(socket, protocolName: 'SOCKS5 代理');
    try {
      await _performSocks5Handshake(
        socket,
        reader,
        uri: uri,
        credentials: proxy.credentials,
        timeout: timeout,
      );
      if (cancelled) {
        throw const SocketException('SOCKS5 代理连接已取消');
      }

      if (uri.scheme.toLowerCase() == 'https') {
        // 暂停而不是取消原订阅，让 SecureSocket.secure 完整接管底层 RawSocket。
        reader.pauseForUpgrade();
        return await SecureSocket.secure(
          socket,
          host: stripHostBrackets(uri.host),
          context: securityContext,
        ).timeout(timeout);
      }

      return _HandshakedSocket(socket, reader);
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }();

  return ConnectionTask.fromSocket(socketFuture, () {
    cancelled = true;
    rawTask.cancel();
    activeSocket?.destroy();
  });
}

/// 当 HTTP 代理凭据含 Dart `_ProxyConfiguration` 无法内联的字符（如 `;` 或空密码）时，
/// 通过显式 `CONNECT` 隧道建立 HTTPS 连接并附带 `Proxy-Authorization`，同时避免 Dart SDK
/// `addProxyCredentials` 遇到 407 时的死循环重试缺陷。
Future<ConnectionTask<Socket>> connectViaHttpTunnel(
  Uri uri,
  ResolvedProxyConfig proxy, {
  required Duration timeout,
  SecurityContext? securityContext,
}) async {
  final proxyHost = stripHostBrackets(proxy.host!.trim());
  final proxyPort = proxy.port!;
  final rawTask = await Socket.startConnect(proxyHost, proxyPort);
  var cancelled = false;
  Socket? activeSocket;

  final socketFuture = () async {
    final socket = await rawTask.socket.timeout(timeout);
    activeSocket = socket;
    if (cancelled) {
      socket.destroy();
      throw const SocketException('HTTP 代理隧道连接已取消');
    }

    final reader = _BufferedSocketReader(socket, protocolName: 'HTTP 代理');
    try {
      final targetHost = stripHostBrackets(uri.host);
      final targetPort = uri.hasPort ? uri.port : 443;
      final authority = '${formatAuthorityHost(targetHost)}:$targetPort';
      final buffer = StringBuffer()
        ..write('CONNECT $authority HTTP/1.1\r\n')
        ..write('Host: $authority\r\n');
      final creds = proxy.credentials;
      if (creds != null && !creds.isEmpty) {
        final token = base64Encode(
          utf8.encode('${creds.username}:${creds.password}'),
        );
        buffer.write('Proxy-Authorization: Basic $token\r\n');
      }
      buffer.write('\r\n');

      socket.add(utf8.encode(buffer.toString()));
      await socket.flush().timeout(timeout);

      final headerBytes = await reader.readUntilCrLfCrLf(timeout);
      final headerText = latin1.decode(headerBytes, allowInvalid: true);
      final statusLine = headerText.split('\r\n').first;
      final parts = statusLine.split(' ');
      final statusCode = parts.length >= 2 ? int.tryParse(parts[1]) : null;
      if (statusCode != HttpStatus.ok) {
        throw HttpException(
          'Proxy failed to establish tunnel (${statusCode ?? 'invalid'})',
          uri: uri,
        );
      }
      if (cancelled) {
        throw const SocketException('HTTP 代理隧道连接已取消');
      }

      reader.pauseForUpgrade();
      return await SecureSocket.secure(
        socket,
        host: targetHost,
        context: securityContext,
      ).timeout(timeout);
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }();

  return ConnectionTask.fromSocket(socketFuture, () {
    cancelled = true;
    rawTask.cancel();
    activeSocket?.destroy();
  });
}

Future<void> _performSocks5Handshake(
  Socket socket,
  _BufferedSocketReader reader, {
  required Uri uri,
  required ProxyCredentials? credentials,
  required Duration timeout,
}) async {
  final hasAuth = credentials != null && !credentials.isEmpty;
  final greeting = hasAuth
      ? Uint8List.fromList([0x05, 0x02, 0x00, 0x02])
      : Uint8List.fromList([0x05, 0x01, 0x00]);
  socket.add(greeting);
  await socket.flush().timeout(timeout);

  final methodReply = await reader.readExact(2, timeout);
  if (methodReply[0] != 0x05) {
    throw SocketException('SOCKS5 代理协议版本无效（${methodReply[0]}）');
  }
  final chosenMethod = methodReply[1];
  if (chosenMethod == 0xFF) {
    throw const SocketException('SOCKS5 代理拒绝当前认证方式');
  }
  if (chosenMethod == 0x02) {
    if (!hasAuth) {
      throw const SocketException('SOCKS5 代理要求用户名和密码认证');
    }
    final userBytes = utf8.encode(credentials.username);
    final passBytes = utf8.encode(credentials.password);
    if (userBytes.length > 255 || passBytes.length > 255) {
      throw const SocketException('SOCKS5 代理用户名或密码超过 255 字节上限');
    }
    final authPacket = BytesBuilder(copy: false)
      ..addByte(0x01)
      ..addByte(userBytes.length)
      ..add(userBytes)
      ..addByte(passBytes.length)
      ..add(passBytes);
    socket.add(authPacket.toBytes());
    await socket.flush().timeout(timeout);

    final authReply = await reader.readExact(2, timeout);
    if (authReply[1] != 0x00) {
      throw const SocketException('SOCKS5 代理认证失败');
    }
  } else if (chosenMethod != 0x00) {
    throw SocketException('SOCKS5 代理返回了不支持的认证方法（$chosenMethod）');
  }

  final targetHost = stripHostBrackets(uri.host);
  final targetPort = uri.hasPort
      ? uri.port
      : (uri.scheme.toLowerCase() == 'https' ? 443 : 80);
  if (targetHost.isEmpty || targetPort < 1 || targetPort > 65535) {
    throw const SocketException('目标地址无效，无法建立 SOCKS5 隧道');
  }

  final connectPacket = BytesBuilder(copy: false)..add([0x05, 0x01, 0x00]);
  final parsedIp = InternetAddress.tryParse(targetHost);
  if (parsedIp != null && parsedIp.type == InternetAddressType.IPv4) {
    connectPacket
      ..addByte(0x01)
      ..add(parsedIp.rawAddress);
  } else if (parsedIp != null && parsedIp.type == InternetAddressType.IPv6) {
    connectPacket
      ..addByte(0x04)
      ..add(parsedIp.rawAddress);
  } else {
    // 域名类型 0x03 由远端代理解析，避免本地 DNS 污染或泄漏。
    final hostBytes = utf8.encode(targetHost);
    if (hostBytes.length > 255) {
      throw const SocketException('目标主机名超过 SOCKS5 长度上限');
    }
    connectPacket
      ..addByte(0x03)
      ..addByte(hostBytes.length)
      ..add(hostBytes);
  }
  connectPacket
    ..addByte((targetPort >> 8) & 0xFF)
    ..addByte(targetPort & 0xFF);

  socket.add(connectPacket.toBytes());
  await socket.flush().timeout(timeout);

  final replyHeader = await reader.readExact(4, timeout);
  if (replyHeader[0] != 0x05) {
    throw SocketException('SOCKS5 代理响应版本无效（${replyHeader[0]}）');
  }
  if (replyHeader[1] != 0x00) {
    throw SocketException(_socks5ReplyErrorMessage(replyHeader[1]));
  }

  // 读完变长绑定地址与 2 字节端口，确保流边界停在应用层首字节前。
  switch (replyHeader[3]) {
    case 0x01:
      await reader.readExact(4 + 2, timeout);
    case 0x03:
      final len = (await reader.readExact(1, timeout))[0];
      await reader.readExact(len + 2, timeout);
    case 0x04:
      await reader.readExact(16 + 2, timeout);
    default:
      throw SocketException('SOCKS5 代理返回了未知地址类型（${replyHeader[3]}）');
  }
}

String _socks5ReplyErrorMessage(int code) => switch (code) {
  0x01 => 'SOCKS5 代理服务器内部错误',
  0x02 => 'SOCKS5 代理规则拒绝连接',
  0x03 => 'SOCKS5 代理提示网络不可达',
  0x04 => 'SOCKS5 代理提示目标主机不可达',
  0x05 => 'SOCKS5 代理提示目标拒绝连接',
  0x06 => 'SOCKS5 代理连接超时（TTL 过期）',
  0x07 => 'SOCKS5 代理不支持 CONNECT 命令',
  0x08 => 'SOCKS5 代理不支持目标地址类型',
  _ => 'SOCKS5 代理连接失败（状态码 $code）',
};

/// 在代理握手期间逐字节读取响应，同时保留握手后可能同包到达的剩余字节。
class _BufferedSocketReader {
  _BufferedSocketReader(Socket socket, {required this.protocolName}) {
    _subscription = socket.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  final String protocolName;
  late final StreamSubscription<Uint8List> _subscription;
  final Queue<Uint8List> _chunks = Queue<Uint8List>();
  int _offset = 0;
  int _available = 0;
  bool _done = false;
  Object? _error;
  StackTrace? _stackTrace;
  Completer<void>? _waiter;

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _chunks.addLast(chunk);
    _available += chunk.length;
    _notify();
  }

  void _onError(Object error, StackTrace stackTrace) {
    _error ??= error;
    _stackTrace ??= stackTrace;
    _notify();
  }

  void _onDone() {
    _done = true;
    _notify();
  }

  void _notify() {
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
    _waiter = null;
  }

  Future<Uint8List> readExact(int count, Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (_available < count) {
      if (_error != null) {
        Error.throwWithStackTrace(_error!, _stackTrace ?? StackTrace.current);
      }
      if (_done) {
        throw SocketException('$protocolName连接提前关闭');
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw SocketException('$protocolName握手超时');
      }
      _waiter ??= Completer<void>();
      await _waiter!.future.timeout(remaining);
    }

    final result = Uint8List(count);
    var written = 0;
    while (written < count) {
      final first = _chunks.first;
      final chunkRemaining = first.length - _offset;
      final take = count - written < chunkRemaining
          ? count - written
          : chunkRemaining;
      result.setRange(written, written + take, first, _offset);
      written += take;
      _offset += take;
      _available -= take;
      if (_offset >= first.length) {
        _chunks.removeFirst();
        _offset = 0;
      }
    }
    return result;
  }

  Future<Uint8List> readUntilCrLfCrLf(
    Duration timeout, {
    int maxBytes = 16384,
  }) async {
    final deadline = DateTime.now().add(timeout);
    final collected = <int>[];
    while (collected.length < maxBytes) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw SocketException('$protocolName握手超时');
      }
      final byte = (await readExact(1, remaining))[0];
      collected.add(byte);
      final n = collected.length;
      if (n >= 4 &&
          collected[n - 4] == 13 &&
          collected[n - 3] == 10 &&
          collected[n - 2] == 13 &&
          collected[n - 1] == 10) {
        return Uint8List.fromList(collected);
      }
    }
    throw SocketException('$protocolName响应头过长');
  }

  void pauseForUpgrade() {
    _subscription.pause();
  }

  Stream<Uint8List> intoStream() {
    _subscription.pause();
    final controller = StreamController<Uint8List>();
    controller.onListen = () {
      while (_chunks.isNotEmpty) {
        final chunk = _chunks.removeFirst();
        final slice = _offset == 0 ? chunk : chunk.sublist(_offset);
        _offset = 0;
        if (slice.isNotEmpty) controller.add(slice);
      }
      _available = 0;
      if (_error != null) {
        controller.addError(_error!, _stackTrace);
        _error = null;
      }
      if (_done) {
        unawaited(controller.close());
        return;
      }
      _subscription
        ..onData((data) {
          if (!controller.isClosed) controller.add(data);
        })
        ..onError((Object error, StackTrace stackTrace) {
          if (!controller.isClosed) controller.addError(error, stackTrace);
        })
        ..onDone(() {
          if (!controller.isClosed) unawaited(controller.close());
        })
        ..resume();
    };
    controller.onPause = _subscription.pause;
    controller.onResume = _subscription.resume;
    controller.onCancel = _subscription.cancel;
    return controller.stream;
  }
}

/// 明文 HTTP 走 SOCKS5 隧道时，将已监听握手的底层 Socket 包装为可被 HttpClient 监听的全新流。
class _HandshakedSocket extends StreamView<Uint8List> implements Socket {
  _HandshakedSocket(this._inner, _BufferedSocketReader reader)
    : super(reader.intoStream());

  final Socket _inner;

  @override
  InternetAddress get address => _inner.address;

  @override
  int get port => _inner.port;

  @override
  InternetAddress get remoteAddress => _inner.remoteAddress;

  @override
  int get remotePort => _inner.remotePort;

  @override
  Encoding get encoding => _inner.encoding;

  @override
  set encoding(Encoding value) => _inner.encoding = value;

  @override
  void add(List<int> data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) =>
      _inner.addStream(stream);

  @override
  Future<dynamic> close() => _inner.close();

  @override
  void destroy() => _inner.destroy();

  @override
  Future<dynamic> get done => _inner.done;

  @override
  Future<dynamic> flush() => _inner.flush();

  @override
  Uint8List getRawOption(RawSocketOption option) => _inner.getRawOption(option);

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _inner.setOption(option, enabled);

  @override
  void setRawOption(RawSocketOption option) => _inner.setRawOption(option);

  @override
  void write(Object? object) => _inner.write(object);

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _inner.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => _inner.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => _inner.writeln(object);
}
