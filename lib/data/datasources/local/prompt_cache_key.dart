import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../../core/error/failure.dart';
import 'key_store.dart';

/// 仅用于派生提示缓存路由标识，与数据库密钥和模型凭据相互独立。
class PromptCacheKey {
  PromptCacheKey([this._store = const SecureKeyStore()]);

  static final shared = PromptCacheKey();
  static const _storageKey = 'prompt_cache_hmac_v1';

  final KeyStore _store;
  Future<Hmac>? _pending;

  /// 同一进程内的并发首请求共用一次初始化。读取失败不覆盖原值。
  Future<String> derive(String input, {String prefix = 'pc_'}) async {
    final pending = _pending ??= _load();
    try {
      final mac = await pending;
      final digest = mac.convert(utf8.encode(input)).toString();
      return '$prefix${digest.substring(0, 48)}';
    } on Object {
      if (identical(pending, _pending)) _pending = null;
      throw const StorageFailure('提示缓存路由密钥不可用');
    }
  }

  Future<Hmac> _load() async {
    final encoded = await _store.read(_storageKey);
    if (encoded != null) {
      final bytes = base64Decode(encoded);
      if (bytes.length != 32) throw const FormatException();
      return Hmac(sha256, bytes);
    }
    final random = Random.secure();
    final bytes = List.generate(32, (_) => random.nextInt(256));
    await _store.write(_storageKey, base64Encode(bytes));
    return Hmac(sha256, bytes);
  }
}
