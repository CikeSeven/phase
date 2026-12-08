import 'dart:convert';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../models/provider_gateway.dart';
import 'key_store.dart';

part 'secure_key_storage.g.dart';

/// 密钥的唯一存取通道（AGENTS.md §5）。
///
/// 模型 API Key、多 Key 池、服务商自定义加密请求头、加密代理凭据、
/// MCP 与网页搜索凭据均只经本存储读写，不进普通持久化、日志或数据模型；
/// 读取失败不自动清空密钥库。
class SecureKeyStorage {
  const SecureKeyStorage([this._store = const SecureKeyStore()]);

  final KeyStore _store;

  Future<String?> readWebSearch(String reference) async {
    try {
      return await _store.read('web_search_secret_$reference');
    } on Object {
      throw const StorageFailure('搜索凭据读取失败');
    }
  }

  Future<void> writeWebSearch(String reference, String value) async {
    try {
      await _store.write('web_search_secret_$reference', value);
    } on Object {
      throw const StorageFailure('搜索凭据保存失败');
    }
  }

  Future<void> deleteWebSearch(String reference) async {
    try {
      await _store.delete('web_search_secret_$reference');
    } on Object {
      throw const StorageFailure('搜索凭据删除失败');
    }
  }

  Future<String?> readMcp(String reference) async {
    try {
      return await _store.read('mcp_secret_$reference');
    } catch (error) {
      throw StorageFailure('读取 MCP 凭据失败', cause: error);
    }
  }

  Future<void> writeMcp(String reference, String value) async {
    try {
      await _store.write('mcp_secret_$reference', value);
    } catch (error) {
      throw StorageFailure('保存 MCP 凭据失败', cause: error);
    }
  }

  Future<void> deleteMcp(String reference) async {
    try {
      await _store.delete('mcp_secret_$reference');
    } catch (error) {
      throw StorageFailure('删除 MCP 凭据失败', cause: error);
    }
  }

  Future<String?> readSsh(String reference) async {
    try {
      return await _store.read('ssh_secret_$reference');
    } catch (error) {
      throw StorageFailure('读取 SSH 凭据失败', cause: error);
    }
  }

  Future<void> writeSsh(String reference, String value) async {
    try {
      await _store.write('ssh_secret_$reference', value);
    } catch (error) {
      throw StorageFailure('保存 SSH 凭据失败', cause: error);
    }
  }

  Future<void> deleteSsh(String reference) async {
    try {
      await _store.delete('ssh_secret_$reference');
    } catch (error) {
      throw StorageFailure('删除 SSH 凭据失败', cause: error);
    }
  }

  String _keyFor(String profileId) => 'api_key_$profileId';
  String _poolKeyFor(String profileId, String keyId) =>
      'api_key_${profileId}_entry_$keyId';
  String _providerHeaderFor(String secretRef) => 'provider_header_$secretRef';
  String _providerProxyFor(String credentialsRef) =>
      'provider_proxy_$credentialsRef';

  Future<String?> read(String profileId) async {
    try {
      return await _store.read(_keyFor(profileId));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('读取模型凭据失败', cause: error);
    }
  }

  Future<void> write(String profileId, String apiKey) =>
      _store.write(_keyFor(profileId), apiKey);

  Future<void> delete(String profileId) => _store.delete(_keyFor(profileId));

  Future<String?> readProfileKeyEntry(String profileId, String keyId) async {
    try {
      return await _store.read(_poolKeyFor(profileId, keyId));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('读取多密钥槽位失败', cause: error);
    }
  }

  Future<void> writeProfileKeyEntry(
    String profileId,
    String keyId,
    String apiKey,
  ) async {
    try {
      await _store.write(_poolKeyFor(profileId, keyId), apiKey);
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('保存多密钥槽位失败', cause: error);
    }
  }

  Future<void> deleteProfileKeyEntry(String profileId, String keyId) async {
    try {
      await _store.delete(_poolKeyFor(profileId, keyId));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('删除多密钥槽位失败', cause: error);
    }
  }

  Future<String?> readProviderHeader(String secretRef) async {
    try {
      return await _store.read(_providerHeaderFor(secretRef));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('读取自定义请求头凭据失败', cause: error);
    }
  }

  Future<void> writeProviderHeader(String secretRef, String value) async {
    try {
      await _store.write(_providerHeaderFor(secretRef), value);
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('保存自定义请求头凭据失败', cause: error);
    }
  }

  Future<void> deleteProviderHeader(String secretRef) async {
    try {
      await _store.delete(_providerHeaderFor(secretRef));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('删除自定义请求头凭据失败', cause: error);
    }
  }

  Future<ProxyCredentials?> readProxyCredentials(String credentialsRef) async {
    try {
      final raw = await _store.read(_providerProxyFor(credentialsRef));
      if (raw == null || raw.isEmpty) return null;
      return ProxyCredentials.tryFromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('读取代理凭据失败', cause: error);
    }
  }

  Future<void> writeProxyCredentials(
    String credentialsRef,
    ProxyCredentials credentials,
  ) async {
    try {
      await _store.write(
        _providerProxyFor(credentialsRef),
        jsonEncode(credentials.toJson()),
      );
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('保存代理凭据失败', cause: error);
    }
  }

  Future<void> deleteProxyCredentials(String credentialsRef) async {
    try {
      await _store.delete(_providerProxyFor(credentialsRef));
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('删除代理凭据失败', cause: error);
    }
  }
}

@Riverpod(keepAlive: true)
SecureKeyStorage secureKeyStorage(Ref ref) {
  return const SecureKeyStorage();
}
